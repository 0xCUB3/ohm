import AppKit

/// What Ohm's Mac shell asks of WebKit: nothing but its version. Its pages live
/// in Ohm's own process and go with their windows, and its key equivalents
/// reach Ohm's menus through AppKit.
@MainActor
final class WebKitShellHost: BrowserMacEngineHost {
    // MARK: - Variables

    /// The system WebKit's version, which the build runs pages in.
    var aboutCredits: String? { WebKitEngineBinding.version }

    // MARK: - Actions - Windows

    func windowClosed(_ windowID: UUID, releasingProfiles profileIDs: [UUID]) {}
}
