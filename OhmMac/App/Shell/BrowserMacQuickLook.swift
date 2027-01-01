import AppKit
import QuickLookUI

/// Presents the shared macOS Quick Look panel for one browser window so Ask
/// pictures, galleries, made files, and downloads share one data source and
/// focused text views never hijack the panel with an empty item list.
@MainActor
final class BrowserMacQuickLook: NSObject, QLPreviewPanelDataSource, QLPreviewPanelDelegate {
    // MARK: - Static Variables

    /// Whose files the one panel of the app showed last. The panel forgets its data source when a popover takes the
    /// keys, so that can't tell.
    private static weak var owner: BrowserMacQuickLook?

    // MARK: - Variables

    private(set) var items: [URL] = []
    private(set) var selectedIndex = 0
    private(set) var ownerTag: String?

    var acceptsControl: Bool { !items.isEmpty }
    /// The panel while it is this window's.
    private var ownedPanel: QLPreviewPanel? {
        Self.owner === self && QLPreviewPanel.sharedPreviewPanelExists() ? QLPreviewPanel.shared() : nil
    }

    // MARK: - Actions - Presentation

    func present(_ selected: URL, in list: [URL] = [], from window: BrowserMacWindow?, tag: String? = nil) {
        let resolved = Self.resolvedItems(selected: selected, in: list)
        items = resolved
        selectedIndex = resolved.firstIndex(of: selected) ?? 0
        ownerTag = tag
        guard let panel = QLPreviewPanel.shared() else { return }
        let host = window ?? (NSApp.keyWindow as? BrowserMacWindow) ?? (NSApp.mainWindow as? BrowserMacWindow)
        // `NSTextView` (including field editors) accepts Quick Look control with an
        // empty data source, which opens the panel showing "No items selected".
        if let host, Self.losesControl(of: panel, in: host) { host.makeFirstResponder(nil) }
        panel.updateController()
        beginControl(of: panel)
        panel.reloadData()
        panel.currentPreviewItemIndex = selectedIndex
        if !panel.isVisible {
            panel.makeKeyAndOrderFront(nil)
        } else {
            panel.refreshCurrentPreviewItem()
        }
    }

    /// Replaces the files `tag` is showing, staying on the one in view while it is still there.
    func refresh(_ list: [URL], tag: String) {
        guard ownerTag == tag, list != items else { return }
        guard !list.isEmpty else { return dismiss(tag: tag) }
        let panel = ownedPanel
        // The arrow keys move the panel's own index.
        let index = panel?.currentPreviewItemIndex ?? selectedIndex
        let shown = items.indices.contains(index) ? items[index] : nil
        items = list
        selectedIndex = shown.flatMap(list.firstIndex) ?? min(max(index, 0), list.count - 1)
        guard let panel else { return }
        beginControl(of: panel)
        panel.reloadData()
        panel.currentPreviewItemIndex = selectedIndex
    }

    func dismiss(tag: String? = nil) {
        if let tag, ownerTag != tag { return }
        let panel = ownedPanel
        items = []
        selectedIndex = 0
        ownerTag = nil
        guard let panel else { return }
        panel.orderOut(nil)
        endControl(of: panel)
        Self.owner = nil
    }

    // MARK: - Actions - Panel control

    /// Whether the panel, which goes to the first taker from the focused responder up, would stop before `host`.
    /// `NSObject` declares `acceptsPreviewPanelControl(_:)` without implementing it, so most responders, such as a
    /// page's view, can't be asked.
    private static func losesControl(of panel: QLPreviewPanel, in host: BrowserMacWindow) -> Bool {
        sequence(first: host.firstResponder ?? host, next: \.nextResponder)
            .prefix { $0 !== host }
            .contains {
                $0.responds(to: #selector(NSObject.acceptsPreviewPanelControl(_:)))
                    && $0.acceptsPreviewPanelControl(panel)
            }
    }

    func beginControl(of panel: QLPreviewPanel) {
        Self.owner = self
        panel.dataSource = self
        panel.delegate = self
    }

    func endControl(of panel: QLPreviewPanel) {
        if panel.dataSource === self { panel.dataSource = nil }
        if panel.delegate === self { panel.delegate = nil }
    }

    // MARK: - Actions - Data source

    nonisolated func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
        MainActor.assumeIsolated { items.count }
    }

    nonisolated func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! {
        let url = MainActor.assumeIsolated { items.indices.contains(index) ? items[index] : nil }
        return url as NSURL?
    }

    // MARK: - Mutators

    private static func resolvedItems(selected: URL, in list: [URL]) -> [URL] {
        guard !list.isEmpty else { return [selected] }
        return list.contains(selected) ? list : [selected] + list
    }
}
