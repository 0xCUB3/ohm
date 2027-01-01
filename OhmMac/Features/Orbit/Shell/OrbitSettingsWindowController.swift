import AppKit
import SwiftUI

/// Presents Ohm's Settings in a dedicated native macOS Preferences `NSWindow`
/// (`⌘,`) that behaves as Safari's does: one width, an icon toolbar, and a
/// height that follows each pane from a fixed top edge.
@MainActor
final class OrbitSettingsWindowController: NSObject, NSWindowDelegate, NSToolbarDelegate {
    // MARK: - Types

    @Observable
    @MainActor
    final class SectionStore {
        var section: OrbitSettingsView.SectionID = .general
        var focusedProviderID: String?
        var revealsClankerMode = false
    }

    // MARK: - Static Variables

    static let shared = OrbitSettingsWindowController()

    private static let windowIdentifier = NSUserInterfaceItemIdentifier("orbit.settings")
    private static let toolbarIdentifier = NSToolbar.Identifier("orbit.settings.toolbar")
    private static let topLeftAutosaveKey = "orbit.settings.topLeft"

    // MARK: - Variables

    private var window: NSWindow?
    private let sectionStore = SectionStore()
    private weak var core: OhmKernel?
    /// The height of the pane shown, as it last laid out.
    private var paneHeight: CGFloat = 0
    /// Whether Context Awareness waits for another sheet to go.
    private var awaitsContextAwareness = false
    private var toolbarItems: [OrbitSettingsView.SectionID: NSToolbarItem] = [:]

    // MARK: - Initializers

    private override init() {
        super.init()
    }

    // MARK: - Actions - Presentation

    /// Shows the Ask pane with `providerID` selected.
    func focusProvider(_ providerID: String?) {
        sectionStore.focusedProviderID = providerID
        guard providerID != nil else { return }
        applySelection(.aiAndMemory)
    }

    /// Opens Settings directly to the native Check Ohm health and diagnostics pane.
    func showHealth(application: BrowserMacApplication) {
        sectionStore.section = .health
        show(application: application)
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
            applySelection(targetSection)
            NSApp.activate()
            existing.makeKeyAndOrderFront(nil)
            return
        }

        core = resolvedBrowser.core
        let initialSection = offered(targetSection)
        sectionStore.section = initialSection

        let settingsWindow = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: OrbitSettingsMetrics.paneWidth, height: 1),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        settingsWindow.title = initialSection.title
        settingsWindow.identifier = Self.windowIdentifier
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
        toolbar.selectedItemIdentifier = initialSection.toolbarItemIdentifier
        settingsWindow.toolbar = toolbar

        let rootView = OrbitSettingsHost(
            sectionStore: sectionStore,
            browser: resolvedBrowser,
            spaceAccess: application.spaceAccess,
            dataDeleter: application.pagePoolRegistry,
            shortcuts: application.shortcuts,
            onPanesChange: { [weak self] in self?.syncPanes() },
            onHeightChange: { [weak self] height in
                self?.paneHeight = height
                self?.resizeWindow()
            }
        )
        .environment(application.ohm)
        .environment(application.softwareUpdates)
        .environment(application.vault)
        .environment(application.sync)
        .environment(resolvedBrowser.core)
        .environment(resolvedBrowser.core.engines)
        .environment(\.filterListUpdater, application.filterLists)
        .environment(\.ohmDiagnostics, application.diagnostics)
        .environment(\.cloudSyncController, application.cloudSync)

        let hosting = NSHostingController(rootView: rootView)
        hosting.sizingOptions = []
        settingsWindow.contentViewController = hosting
        // The pane reports its height as it lays out, so the window opens at it.
        settingsWindow.setContentSize(NSSize(width: OrbitSettingsMetrics.paneWidth, height: 600))
        hosting.view.layoutSubtreeIfNeeded()
        settingsWindow.setContentSize(NSSize(width: OrbitSettingsMetrics.paneWidth, height: paneHeight))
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

    /// Shows Context Awareness over Settings, or once the sheet that is there now is done.
    func showContextAwareness() {
        guard let window, !OhmMenuBarWatcher.shared.showsSettings else { return }
        awaitsContextAwareness = window.attachedSheet != nil
        if !awaitsContextAwareness { OhmMenuBarWatcher.shared.showsSettings = true }
    }

    // MARK: - Actions - Selection

    private var panes: [OrbitSettingsView.SectionID] {
        OrbitSettingsView.SectionID.panes(
            offersExtensions: core?.state.offers(.extensions) == true,
            showsFeatureFlags: UserDefaults.standard.bool(forKey: OrbitSettingsView.SectionID.showsFeatureFlagsKey))
    }

    /// `section`, or Advanced for one the toolbar does not offer now.
    private func offered(_ section: OrbitSettingsView.SectionID) -> OrbitSettingsView.SectionID {
        panes.contains(section) ? section : .advanced
    }

    private func applySelection(_ section: OrbitSettingsView.SectionID) {
        guard let window else {
            sectionStore.section = section
            return
        }
        let section = offered(section)
        if section != .aiAndMemory { sectionStore.revealsClankerMode = false }
        sectionStore.section = section
        window.title = section.title
        window.toolbar?.selectedItemIdentifier = section.toolbarItemIdentifier
    }

    /// Shows the panes offered now, leaving one that went away.
    private func syncPanes() {
        guard let toolbar = window?.toolbar else { return }
        let identifiers = panes.map(\.toolbarItemIdentifier)
        if toolbar.itemIdentifiers != identifiers { toolbar.itemIdentifiers = identifiers }
        if let item = toolbarItems[.aiAndMemory] {
            let section = OrbitSettingsView.SectionID.aiAndMemory
            item.label = section.title
            item.image = NSImage(systemSymbolName: section.symbol, accessibilityDescription: section.title)
        }
        applySelection(sectionStore.section)
    }

    /// Gives the window its pane's height, or as much as the screen has, keeping its top edge.
    private func resizeWindow() {
        guard let window else { return }
        var frame = window.frame
        let visible = (window.screen ?? NSScreen.main)?.visibleFrame ?? frame
        let top = frame.maxY
        frame.size.height = min(paneHeight + frame.height - window.contentLayoutRect.height, visible.height)
        frame.origin.y = max(top - frame.height, visible.minY)
        guard abs(frame.height - window.frame.height) > 0.5 else { return }
        // SwiftUI reports the height while it lays out, when a window must not resize.
        Task { window.animator().setFrame(frame, display: true) }
    }

    @objc private func selectToolbarItem(_ sender: NSToolbarItem) {
        guard let section = OrbitSettingsView.SectionID(toolbarItemIdentifier: sender.itemIdentifier) else { return }
        if section == .aiAndMemory, let event = NSApp.currentEvent,
            event.type == .leftMouseUp || event.type == .leftMouseDown, event.clickCount == 5
        {
            sectionStore.revealsClankerMode = true
        }
        applySelection(section)
    }

    // MARK: - NSToolbarDelegate

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        panes.map(\.toolbarItemIdentifier)
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        OrbitSettingsView.SectionID.allCases.map(\.toolbarItemIdentifier)
    }

    func toolbarSelectableItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarAllowedItemIdentifiers(toolbar)
    }

    func toolbar(
        _ toolbar: NSToolbar,
        itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier,
        willBeInsertedIntoToolbar flag: Bool
    ) -> NSToolbarItem? {
        guard let section = OrbitSettingsView.SectionID(toolbarItemIdentifier: itemIdentifier) else { return nil }
        if let cached = toolbarItems[section] { return cached }
        let item = NSToolbarItem(itemIdentifier: itemIdentifier)
        item.label = section.title
        item.image = NSImage(systemSymbolName: section.symbol, accessibilityDescription: section.title)
        item.target = self
        item.action = #selector(selectToolbarItem(_:))
        toolbarItems[section] = item
        return item
    }

    // MARK: - NSWindowDelegate

    func windowDidMove(_ notification: Notification) {
        saveTopLeft(from: notification)
    }

    func windowDidEndSheet(_ notification: Notification) {
        guard awaitsContextAwareness, (notification.object as? NSWindow) === window else { return }
        // The sheet is still attached while AppKit says so.
        Task { if awaitsContextAwareness { showContextAwareness() } }
    }

    func windowWillClose(_ notification: Notification) {
        guard (notification.object as? NSWindow) === window else { return }
        saveTopLeft(from: notification)
        let closing = window
        window = nil
        sectionStore.revealsClankerMode = false
        awaitsContextAwareness = false
        (OhmMenuBarWatcher.shared.showsSettings, OhmMenuBarWatcher.shared.episodeToShow) = (false, nil)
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
        let onPanesChange: () -> Void
        let onHeightChange: (CGFloat) -> Void

        @AppStorage(OrbitSettingsView.SectionID.showsFeatureFlagsKey) private var showsFeatureFlags = false

        var body: some View {
            OrbitSettingsView(
                browser: browser,
                spaceAccess: spaceAccess,
                dataDeleter: dataDeleter,
                shortcuts: shortcuts,
                selection: $sectionStore.section,
                focusedProviderID: $sectionStore.focusedProviderID,
                onHeightChange: onHeightChange
            )
            .environment(\.revealsClankerMode, sectionStore.revealsClankerMode)
            .onChange(of: AgentTerminology.shared.clankerMode) { onPanesChange() }
            .onChange(of: showsFeatureFlags) { onPanesChange() }
            .onChange(of: OhmAIFeatures.shared.isEnabled) { onPanesChange() }
            .onChange(of: browser.core.state.offers(.extensions)) { onPanesChange() }
        }
    }
}

extension OrbitSettingsView.SectionID {
    var toolbarItemIdentifier: NSToolbarItem.Identifier {
        NSToolbarItem.Identifier("orbit.settings.pane.\(rawValue)")
    }

    init?(toolbarItemIdentifier: NSToolbarItem.Identifier) {
        let prefix = "orbit.settings.pane."
        guard toolbarItemIdentifier.rawValue.hasPrefix(prefix) else { return nil }
        self.init(rawValue: String(toolbarItemIdentifier.rawValue.dropFirst(prefix.count)))
    }
}
