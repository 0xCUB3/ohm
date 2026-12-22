import AppKit
import SwiftUI

/// Presents Ohm's Passwords in a window of its own, as macOS keeps them in an app of their own. The window
/// opens locked, and closing it forgets the device owner's approval.
@MainActor
final class OrbitPasswordsWindowController: NSObject, NSWindowDelegate {
    // MARK: - Static Variables

    static let shared = OrbitPasswordsWindowController()

    private static let windowIdentifier = NSUserInterfaceItemIdentifier("orbit.passwords")
    private static let size = NSSize(width: 920, height: 560)
    private static let minimumSize = NSSize(width: 760, height: 420)

    // MARK: - Variables

    private var window: NSWindow?
    private var model: OrbitPasswordsModel?

    // MARK: - Initializers

    private override init() {
        super.init()
    }

    // MARK: - Actions - Presentation

    /// Shows or brings forward the one Passwords window, on `spaceID` when it names a Space.
    func show(application: BrowserMacApplication, spaceID: UUID? = nil) {
        if let window, let model {
            if let spaceID { model.show(spaceID) }
            NSApp.activate()
            window.makeKeyAndOrderFront(nil)
            return
        }
        let model = OrbitPasswordsModel(
            browser: application.browser.profileSettingsBrowser, spaceAccess: application.spaceAccess,
            vault: application.vault, spaceID: spaceID)
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: Self.size),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false)
        window.title = String(localized: "Passwords")
        window.identifier = Self.windowIdentifier
        window.toolbarStyle = .unified
        window.contentMinSize = Self.minimumSize
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.tabbingMode = .disallowed
        window.delegate = self
        let hosting = NSHostingController(rootView: OrbitPasswordsView(model: model))
        hosting.sizingOptions = []
        hosting.sceneBridgingOptions = [.toolbars, .title]
        window.contentViewController = hosting
        window.setContentSize(Self.size)
        window.center()
        window.setFrameAutosaveName(Self.windowIdentifier.rawValue)
        self.model = model
        self.window = window
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    // MARK: - Actions - Closing

    func windowWillClose(_ notification: Notification) {
        guard let closing = notification.object as? NSWindow, closing === window else { return }
        model?.lock()
        model = nil
        window = nil
        Task { closing.contentViewController = nil }
    }
}

extension EnvironmentValues {
    /// Shows a Space's passwords in the Passwords window.
    @Entry var openPasswords: @MainActor (UUID) -> Void = { _ in }
}
