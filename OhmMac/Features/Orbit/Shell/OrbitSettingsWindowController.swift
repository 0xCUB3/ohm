import AppKit
import SwiftUI

/// Presents Ohm's Settings in a dedicated native macOS `NSWindow` (`⌘,`) rather
/// than an in-tab Settings page, matching Orbit's strict macOS restraint.
@MainActor
final class OrbitSettingsWindowController: NSObject, NSWindowDelegate {
    // MARK: - Types

    @Observable
    @MainActor
    final class SectionStore {
        var section: OrbitSettingsView.SectionID = .general
        var focusedProviderID: String?
    }

    // MARK: - Static Variables

    static let shared = OrbitSettingsWindowController()

    // MARK: - Variables

    private var window: NSWindow?
    private let sectionStore = SectionStore()

    // MARK: - Initializers

    private override init() {
        super.init()
    }

    // MARK: - Actions

    /// Requests that the Providers pane auto-expand and focus `providerID`.
    func focusProvider(_ providerID: String?) {
        sectionStore.focusedProviderID = providerID
    }

    /// Shows or brings forward the single native macOS Settings window,
    /// optionally routing directly to a specific destination.
    func show(
        application: BrowserMacApplication,
        browser: BrowserStore? = nil,
        destination: BrowserSettingsDestination? = nil
    ) {
        let resolvedBrowser = (browser ?? application.browser).profileSettingsBrowser
        if let destination {
            sectionStore.section = OrbitSettingsView.SectionID.from(destination)
        }

        if let existing = window {
            NSApp.activate()
            if existing.isMiniaturized { existing.deminiaturize(nil) }
            existing.makeKeyAndOrderFront(nil)
            return
        }

        let settingsWindow = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 860, height: 620),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        settingsWindow.title = String(localized: "Settings")
        settingsWindow.identifier = NSUserInterfaceItemIdentifier("orbit.settings")
        settingsWindow.minSize = NSSize(width: 740, height: 520)
        settingsWindow.toolbarStyle = .unified
        settingsWindow.isMovableByWindowBackground = false
        settingsWindow.isReleasedWhenClosed = false
        settingsWindow.tabbingMode = .disallowed
        settingsWindow.delegate = self

        let rootView = OrbitSettingsHost(
            sectionStore: sectionStore,
            browser: resolvedBrowser,
            spaceAccess: application.spaceAccess,
            dataDeleter: application.pagePoolRegistry,
            shortcuts: application.shortcuts
        )
        .environment(application.ohm)
        .environment(application.vault)
        .environment(application.cloudSync)
        .environment(resolvedBrowser.core)
        .environment(resolvedBrowser.core.engines)
        .environment(\.filterListUpdater, application.filterLists)

        let hosting = NSHostingController(rootView: rootView)
        settingsWindow.contentViewController = hosting
        let autosaveName = NSWindow.FrameAutosaveName("orbit.settings")
        if !settingsWindow.setFrameUsingName(autosaveName) {
            settingsWindow.setContentSize(NSSize(width: 860, height: 620))
            settingsWindow.center()
        }
        settingsWindow.setFrameAutosaveName(autosaveName)

        window = settingsWindow
        NSApp.activate()
        settingsWindow.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        guard (notification.object as? NSWindow) === window else { return }
        let closing = window
        window = nil
        closing?.setFrameAutosaveName("")
        Task { @MainActor [closing] in
            closing?.contentViewController = nil
        }
    }

    private struct OrbitSettingsHost: View {
        @Bindable var sectionStore: SectionStore
        let browser: BrowserStore
        let spaceAccess: BrowserSpaceAccessController
        let dataDeleter: any BrowserSpaceDataDeleting
        let shortcuts: BrowserShortcutStore

        var body: some View {
            OrbitSettingsView(
                browser: browser,
                spaceAccess: spaceAccess,
                dataDeleter: dataDeleter,
                shortcuts: shortcuts,
                selection: $sectionStore.section,
                focusedProviderID: $sectionStore.focusedProviderID
            )
        }
    }
}
