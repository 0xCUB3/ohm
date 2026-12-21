import AppKit
import SwiftUI

/// Presents Ohm's Settings in a dedicated native macOS Preferences `NSWindow`
/// (`⌘,`) with a Safari-style icon toolbar and restrained per-pane sizing.
@MainActor
final class OrbitSettingsWindowController: NSObject, NSWindowDelegate, NSToolbarDelegate {
    // MARK: - Types

    @Observable
    @MainActor
    final class SectionStore {
        var section: OrbitSettingsView.SectionID = .general
        var focusedProviderID: String?
    }

    // MARK: - Static Variables

    static let shared = OrbitSettingsWindowController()

    private static let windowIdentifier = NSUserInterfaceItemIdentifier("orbit.settings")
    private static let toolbarIdentifier = NSToolbar.Identifier("orbit.settings.toolbar")
    private static let defaultContentWidth: CGFloat = 680
    private static let minWindowWidth: CGFloat = 620
    private static let maxWindowWidth: CGFloat = 860
    private static let minWindowHeight: CGFloat = 150
    private static let topLeftAutosaveKey = "orbit.settings.topLeft"

    // MARK: - Variables

    private var window: NSWindow?
    private let sectionStore = SectionStore()
    private var toolbarItems: [OrbitSettingsView.MacPane: NSToolbarItem] = [:]

    // MARK: - Initializers

    private override init() {
        super.init()
    }

    // MARK: - Actions - Presentation

    /// Requests that the Providers pane auto-expand and focus `providerID`.
    func focusProvider(_ providerID: String?) {
        sectionStore.focusedProviderID = providerID
        guard providerID != nil else { return }
        applySelection(.aiAndMemory, animated: true)
    }

    /// Shows or brings forward the single native macOS Settings window,
    /// optionally routing directly to a specific destination.
    func show(
        application: BrowserMacApplication,
        browser: BrowserStore? = nil,
        destination: BrowserSettingsDestination? = nil
    ) {
        let resolvedBrowser = (browser ?? application.browser).profileSettingsBrowser
        let targetSection =
            destination.map(OrbitSettingsView.SectionID.from)
            ?? sectionStore.section

        if let existing = window {
            applySelection(targetSection, animated: true)
            NSApp.activate()
            if existing.isMiniaturized { existing.deminiaturize(nil) }
            existing.makeKeyAndOrderFront(nil)
            return
        }

        sectionStore.section = targetSection
        let initialPane = targetSection.macPane

        let settingsWindow = NSWindow(
            contentRect: NSRect(
                x: 0,
                y: 0,
                width: Self.defaultContentWidth,
                height: clampedContentHeight(for: initialPane, on: NSScreen.main)
            ),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        settingsWindow.title = initialPane.title
        settingsWindow.identifier = Self.windowIdentifier
        settingsWindow.minSize = NSSize(width: Self.minWindowWidth, height: Self.minWindowHeight)
        settingsWindow.maxSize = NSSize(width: Self.maxWindowWidth, height: 1200)
        settingsWindow.toolbarStyle = .preference
        settingsWindow.isMovableByWindowBackground = false
        settingsWindow.isReleasedWhenClosed = false
        settingsWindow.tabbingMode = .disallowed
        settingsWindow.delegate = self

        let toolbar = NSToolbar(identifier: Self.toolbarIdentifier)
        toolbar.delegate = self
        toolbar.displayMode = .iconAndLabel
        toolbar.allowsUserCustomization = false
        toolbar.autosavesConfiguration = false
        toolbar.selectedItemIdentifier = initialPane.toolbarItemIdentifier
        settingsWindow.toolbar = toolbar

        let rootView = OrbitSettingsHost(
            sectionStore: sectionStore,
            browser: resolvedBrowser,
            spaceAccess: application.spaceAccess,
            dataDeleter: application.pagePoolRegistry,
            shortcuts: application.shortcuts,
            onSelectSection: { [weak self] section in
                self?.syncChrome(for: section.macPane, animated: true)
            }
        )
        .environment(application.ohm)
        .environment(application.vault)
        .environment(application.cloudSync)
        .environment(resolvedBrowser.core)
        .environment(resolvedBrowser.core.engines)
        .environment(\.filterListUpdater, application.filterLists)

        let hosting = NSHostingController(rootView: rootView)
        settingsWindow.contentViewController = hosting

        let initialSize = NSSize(
            width: Self.defaultContentWidth,
            height: clampedContentHeight(for: initialPane, on: NSScreen.main)
        )
        settingsWindow.setContentSize(initialSize)
        if let saved = UserDefaults.standard.string(forKey: Self.topLeftAutosaveKey) {
            let point = NSPointFromString(saved)
            let onScreen = NSScreen.screens.contains { $0.visibleFrame.insetBy(dx: -40, dy: -40).contains(point) }
            if onScreen {
                settingsWindow.setFrameTopLeftPoint(point)
            } else {
                settingsWindow.center()
            }
        } else {
            settingsWindow.center()
        }

        window = settingsWindow
        NSApp.activate()
        settingsWindow.makeKeyAndOrderFront(nil)
    }

    // MARK: - Actions - Selection

    private func applySelection(_ section: OrbitSettingsView.SectionID, animated: Bool) {
        sectionStore.section = section
        syncChrome(for: section.macPane, animated: animated)
    }

    private func syncChrome(for pane: OrbitSettingsView.MacPane, animated: Bool) {
        guard let window else { return }
        if window.title != pane.title {
            window.title = pane.title
        }
        if window.toolbar?.selectedItemIdentifier != pane.toolbarItemIdentifier {
            window.toolbar?.selectedItemIdentifier = pane.toolbarItemIdentifier
        }
        resizeWindow(window, for: pane, animated: animated)
    }

    private func resizeWindow(_ window: NSWindow, for pane: OrbitSettingsView.MacPane, animated: Bool) {
        let targetContentHeight = clampedContentHeight(for: pane, on: window.screen ?? NSScreen.main)
        let currentFrame = window.frame
        let contentRect = NSRect(
            origin: .zero,
            size: NSSize(
                width: max(Self.minWindowWidth, min(Self.maxWindowWidth, window.contentLayoutRect.width)),
                height: targetContentHeight
            )
        )
        let targetFrameSize = window.frameRect(forContentRect: contentRect).size
        guard abs(currentFrame.height - targetFrameSize.height) > 2 else { return }

        var nextFrame = currentFrame
        nextFrame.origin.y = currentFrame.maxY - targetFrameSize.height
        nextFrame.size.height = targetFrameSize.height
        if let screen = window.screen ?? NSScreen.main {
            let visible = screen.visibleFrame
            if nextFrame.minY < visible.minY {
                nextFrame.origin.y = visible.minY
            }
            if nextFrame.maxY > visible.maxY {
                nextFrame.origin.y = visible.maxY - nextFrame.height
            }
        }
        window.setFrame(nextFrame, display: true, animate: animated)
    }

    private func clampedContentHeight(for pane: OrbitSettingsView.MacPane, on screen: NSScreen?) -> CGFloat {
        let maxHeight = (screen?.visibleFrame.height ?? 900) - 140
        return max(Self.minWindowHeight, min(pane.preferredContentHeight, maxHeight))
    }

    @objc private func selectToolbarItem(_ sender: NSToolbarItem) {
        guard let pane = OrbitSettingsView.MacPane(toolbarItemIdentifier: sender.itemIdentifier) else { return }
        applySelection(pane.defaultSection, animated: true)
    }

    // MARK: - NSToolbarDelegate

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        OrbitSettingsView.MacPane.allCases.map(\.toolbarItemIdentifier)
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar)
    }

    func toolbarSelectableItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar)
    }

    func toolbar(
        _ toolbar: NSToolbar,
        itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier,
        willBeInsertedIntoToolbar flag: Bool
    ) -> NSToolbarItem? {
        guard let pane = OrbitSettingsView.MacPane(toolbarItemIdentifier: itemIdentifier) else { return nil }
        if let cached = toolbarItems[pane] { return cached }
        let item = NSToolbarItem(itemIdentifier: itemIdentifier)
        item.label = pane.title
        item.paletteLabel = pane.title
        item.toolTip = pane.title
        item.image = NSImage(systemSymbolName: pane.symbol, accessibilityDescription: pane.title)
        item.target = self
        item.action = #selector(selectToolbarItem(_:))
        toolbarItems[pane] = item
        return item
    }

    // MARK: - NSWindowDelegate

    func windowDidMove(_ notification: Notification) {
        saveTopLeft(from: notification)
    }

    func windowWillClose(_ notification: Notification) {
        guard (notification.object as? NSWindow) === window else { return }
        saveTopLeft(from: notification)
        let closing = window
        window = nil
        toolbarItems.removeAll()
        Task { @MainActor [closing] in
            closing?.contentViewController = nil
        }
    }

    private func saveTopLeft(from notification: Notification) {
        guard let win = notification.object as? NSWindow, win === window else { return }
        let topLeft = NSPoint(x: win.frame.minX, y: win.frame.maxY)
        UserDefaults.standard.set(NSStringFromPoint(topLeft), forKey: Self.topLeftAutosaveKey)
    }

    // MARK: - Host View

    private struct OrbitSettingsHost: View {
        @Bindable var sectionStore: SectionStore
        let browser: BrowserStore
        let spaceAccess: BrowserSpaceAccessController
        let dataDeleter: any BrowserSpaceDataDeleting
        let shortcuts: BrowserShortcutStore
        let onSelectSection: (OrbitSettingsView.SectionID) -> Void

        var body: some View {
            OrbitSettingsView(
                browser: browser,
                spaceAccess: spaceAccess,
                dataDeleter: dataDeleter,
                shortcuts: shortcuts,
                selection: Binding(
                    get: { sectionStore.section },
                    set: { next in
                        sectionStore.section = next
                        onSelectSection(next)
                    }
                ),
                focusedProviderID: $sectionStore.focusedProviderID
            )
        }
    }
}

extension OrbitSettingsView.MacPane {
    var toolbarItemIdentifier: NSToolbarItem.Identifier {
        NSToolbarItem.Identifier("orbit.settings.pane.\(rawValue)")
    }

    init?(toolbarItemIdentifier: NSToolbarItem.Identifier) {
        let prefix = "orbit.settings.pane."
        guard toolbarItemIdentifier.rawValue.hasPrefix(prefix) else { return nil }
        self.init(rawValue: String(toolbarItemIdentifier.rawValue.dropFirst(prefix.count)))
    }
}
