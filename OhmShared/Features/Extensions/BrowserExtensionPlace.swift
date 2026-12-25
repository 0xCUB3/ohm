import Foundation

// MARK: - Types

/// What an extension's button shows for one page.
struct BrowserExtensionAction {
    var icon: BrowserExtensionImage?
    var badge = ""
    var label = ""
    var isEnabled = true
    var hasPopup = false
    var isActive = false
}

/// An engine that runs the person's extensions, as the toolbar and Settings
/// use it. Which extensions there are, their order and what the person chose
/// are the core's, the same for every engine; a place answers only for what
/// its own running copy shows and does.
@MainActor
protocol BrowserExtensionPlace: AnyObject {
    var engine: EngineKind { get }

    // MARK: - Actions - Toolbar

    /// The extension's button for `page`, or for a window showing none; nil
    /// while the engine isn't running it.
    func action(
        of extensionID: String, for page: BrowserPlatformPage?, in pool: BrowserPlatformPagePool, space: SpaceModel
    ) -> BrowserExtensionAction?
    func icon(of extensionID: String, in space: SpaceModel) async -> BrowserExtensionImage?
    func perform(
        _ extensionID: String, for page: BrowserPlatformPage?, in pool: BrowserPlatformPagePool, space: SpaceModel)
    /// Opens the extension's side panel beside `page`, or nil when it has none there.
    func sidePanel(of extensionID: String, for page: BrowserPlatformPage?, in pool: BrowserPlatformPagePool) -> (
        @MainActor () -> Void
    )?

    // MARK: - Actions - Popups

    /// The extension whose popup shows in `pool`'s window.
    func shownPopup(in pool: BrowserPlatformPagePool) -> String?
    func closePopup(in pool: BrowserPlatformPagePool)

    // MARK: - Actions - Extensions

    func openOptions(_ extensionID: String, in space: SpaceModel)
    #if os(macOS)
        /// Runs the shortcut an extension binds to `event`, and answers whether one did.
        func performShortcut(for event: BrowserExtensionKeyEvent, page: BrowserPage) -> Bool
    #endif
    /// Whether a newer version waits for the person, since it asks for more.
    func holdsUpdate(of extensionID: String, in space: SpaceModel) -> Bool
    /// Restates the install button of every open store listing.
    func restateListings()
}

extension BrowserExtensionPlace {
    func sidePanel(of extensionID: String, for page: BrowserPlatformPage?, in pool: BrowserPlatformPagePool) -> (
        @MainActor () -> Void
    )? { nil }
    func holdsUpdate(of extensionID: String, in space: SpaceModel) -> Bool { false }
    func restateListings() {}
}

/// An engine the core runs directly that has extensions of its own.
@MainActor
protocol BrowserExtensionPlaceProviding: AnyObject {
    var extensionPlace: any BrowserExtensionPlace { get }
}
