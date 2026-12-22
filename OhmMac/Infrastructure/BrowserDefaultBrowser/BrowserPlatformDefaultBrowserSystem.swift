import AppKit
import Foundation

@MainActor
enum BrowserPlatformDefaultBrowserSystem {
    static let platform = DevicePlatform.desktop

    static func checkStatus() throws -> Bool {
        let workspace = NSWorkspace.shared
        let applicationBundleID = Bundle.main.bundleIdentifier
        let destinationStrings = [
            "http://example.invalid/",
            "https://example.invalid/",
        ]
        let destinations = destinationStrings.compactMap(URL.init(string:))
        guard destinations.count == destinationStrings.count else {
            return false
        }

        return destinations.allSatisfy { destination in
            guard
                let handlerURL = workspace.urlForApplication(
                    toOpen: destination
                )
            else {
                return false
            }
            return Bundle(url: handlerURL)?.bundleIdentifier
                == applicationBundleID
        }
    }

    static func requestDefault() async throws {
        let applicationURL = Bundle.main.bundleURL
        for scheme in WebScheme.all {
            try await NSWorkspace.shared.setDefaultApplication(at: applicationURL, toOpenURLsWithScheme: scheme.name)
        }
    }

    static func openSettings() {
        NSWorkspace.shared.open(
            URL(
                fileURLWithPath:
                    "/System/Applications/System Settings.app"
            )
        )
    }
}
