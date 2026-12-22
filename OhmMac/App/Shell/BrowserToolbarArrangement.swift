import AppKit

/// Keeps the toolbar items the person removed out of every window. AppKit
/// would keep an arrangement for toolbars sharing an identifier, but it adds
/// to each what is added to one and raises when a toolbar already has it, as
/// SwiftUI's own updates make happen, and SwiftUI starts each toolbar over.
/// So each window's toolbar has an identifier of its own, and its items ask
/// here whether they start out hidden.
@MainActor
final class BrowserToolbarArrangement: NSObject {
    // MARK: - Static Variables

    private static let hiddenKey = "ohm.toolbar.hiddenItems"

    // MARK: - Variables

    private weak var window: NSWindow?
    private let key: String
    private let defaults: UserDefaults
    /// What the toolbar showed when the customization palette opened.
    private var shownBefore: Set<String>?

    private var shown: Set<String> { Set(window?.toolbar?.items.map(\.itemIdentifier.rawValue) ?? []) }

    // MARK: - Initializers

    init(of window: NSWindow, identifiedBy windowID: UUID, defaults: UserDefaults = .standard) {
        self.window = window
        self.defaults = defaults
        key = "NSToolbar Configuration " + Self.identifier(for: windowID)
        super.init()
        let center = NotificationCenter.default
        // The customization palette is a sheet.
        center.addObserver(self, selector: #selector(began), name: NSWindow.willBeginSheetNotification, object: window)
        center.addObserver(self, selector: #selector(ended), name: NSWindow.didEndSheetNotification, object: window)
        center.addObserver(self, selector: #selector(end), name: NSApplication.willTerminateNotification, object: nil)
    }

    // MARK: - Actions

    static func identifier(for windowID: UUID) -> String { "browser.\(windowID.uuidString)" }

    static func hides(_ item: String, in defaults: UserDefaults = .standard) -> Bool {
        defaults.stringArray(forKey: hiddenKey)?.contains(item) == true
    }

    @objc private func began() { shownBefore = shown }

    @objc private func ended() {
        guard let before = shownBefore else { return }
        shownBefore = nil
        let after = shown
        guard before != after else { return }
        let hidden = Set(defaults.stringArray(forKey: Self.hiddenKey) ?? []).union(before).subtracting(after)
        defaults.set(hidden.sorted(), forKey: Self.hiddenKey)
    }

    /// Leaves nothing of AppKit's behind for the window, which closed or quits.
    @objc func end() {
        NotificationCenter.default.removeObserver(self)
        defaults.removeObject(forKey: key)
    }
}
