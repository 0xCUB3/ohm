import AppKit
import SwiftUI

/// Presents Ohm's Settings in a dedicated native macOS `NSWindow` (`⌘,`) rather
/// than an in-tab Settings page, matching Orbit's strict macOS restraint.
@MainActor
final class OrbitSettingsWindowController: NSObject, NSWindowDelegate {
    static let shared = OrbitSettingsWindowController()

    private var window: NSWindow?
    private let sectionStore = SectionStore()

    @Observable
    @MainActor
    final class SectionStore {
        var section: OrbitSettingsView.SectionID = .general
    }

    private override init() {
        super.init()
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
        settingsWindow.titleVisibility = .hidden
        settingsWindow.titlebarAppearsTransparent = true
        settingsWindow.titlebarSeparatorStyle = .none
        settingsWindow.isOpaque = false
        settingsWindow.backgroundColor = .clear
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
        let sectionStore: SectionStore
        let browser: BrowserStore
        let spaceAccess: BrowserSpaceAccessController
        let dataDeleter: any BrowserSpaceDataDeleting
        let shortcuts: BrowserShortcutStore

        @Environment(\.colorScheme) private var colorScheme
        @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

        var body: some View {
            OrbitSettingsView(
                browser: browser,
                spaceAccess: spaceAccess,
                dataDeleter: dataDeleter,
                shortcuts: shortcuts,
                initialSection: sectionStore.section
            )
            .background {
                if reduceTransparency {
                    Color(nsColor: .windowBackgroundColor)
                        .ignoresSafeArea()
                } else {
                    ZStack {
                        OrbitVisualEffectRepresentable(
                            material: .sidebar,
                            blendingMode: .behindWindow,
                            state: .followsWindowActiveState
                        )
                        OrbitTokens.windowTint(for: colorScheme)
                    }
                    .ignoresSafeArea()
                }
            }
        }
    }
}
