import AppKit

// MARK: - Types

/// What an extension's button shows for one page.
struct BrowserExtensionAction {
    var icon: NSImage?
    var badge = ""
    var label = ""
    var isEnabled = true
    var hasPopup = false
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
    func action(of extensionID: String, for page: BrowserPage?, in pool: BrowserPagePool, space: SpaceModel)
        -> BrowserExtensionAction?
    func icon(of extensionID: String, in space: SpaceModel) async -> NSImage?
    func perform(_ extensionID: String, for page: BrowserPage?, in pool: BrowserPagePool, space: SpaceModel)
    /// Opens the extension's side panel beside `page`, or nil when it has none there.
    func sidePanel(of extensionID: String, for page: BrowserPage?, in pool: BrowserPagePool) -> (@MainActor () -> Void)?

    // MARK: - Actions - Popups

    /// The extension whose popup shows in `pool`'s window.
    func shownPopup(in pool: BrowserPagePool) -> String?
    func closePopup(in pool: BrowserPagePool)

    // MARK: - Actions - Extensions

    func openOptions(_ extensionID: String, in space: SpaceModel)
    /// Runs the shortcut an extension binds to `event`, and answers whether one did.
    func performShortcut(for event: NSEvent, page: BrowserPage) -> Bool
    /// Whether a newer version waits for the person, since it asks for more.
    func holdsUpdate(of extensionID: String, in space: SpaceModel) -> Bool
    /// Restates the install button of every open store listing.
    func restateListings()
}

extension BrowserExtensionPlace {
    func sidePanel(of extensionID: String, for page: BrowserPage?, in pool: BrowserPagePool) -> (@MainActor () -> Void)?
    { nil }
    func holdsUpdate(of extensionID: String, in space: SpaceModel) -> Bool { false }
    func restateListings() {}
}

/// An engine the core runs directly that has extensions of its own.
@MainActor
protocol BrowserExtensionPlaceProviding: AnyObject {
    var extensionPlace: any BrowserExtensionPlace { get }
}
