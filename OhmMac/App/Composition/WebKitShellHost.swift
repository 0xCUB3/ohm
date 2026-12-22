import AppKit

/// What Ohm's Mac shell asks of WebKit: only the shortcuts and popups of the
/// extensions its pages run. Its pages live in Ohm's own process and go with
/// their windows, and its key equivalents reach Ohm's menus through AppKit.
@MainActor
final class WebKitShellHost: BrowserMacEngineHost {
    // MARK: - Variables

    /// The system WebKit's version, which the build runs pages in.
    var aboutCredits: String? { WebKitEngineBinding.version }
    var importedExtensionInstaller: (any BrowserImportedExtensionInstalling)? { nil }

    // MARK: - Actions - Windows

    func windowClosed(_ windowID: UUID, releasingProfiles profileIDs: [UUID]) {}

    // MARK: - Actions - Shortcuts

    func handleUnclaimedShortcut(_ event: NSEvent, page: BrowserPage) -> Bool {
        guard #available(macOS 15.4, *), !page.isPrivateBrowsing else { return false }
        let store = page.webKitEnginePage?.binding?.extensions as? WebKitExtensionStore
        return store?.performCommand(for: event, in: page.profileID) ?? false
    }

    // MARK: - Actions - Extensions

    func opensExtensions(in space: SpaceModel, page: BrowserPage?) -> Bool { false }

    func openNextExtension(in space: SpaceModel, page: BrowserPage?, window: NSWindow?) {}
}
