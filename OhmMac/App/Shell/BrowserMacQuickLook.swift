import AppKit
import QuickLookUI

/// Presents the shared macOS Quick Look panel for one browser window so Ask
/// pictures, galleries, made files, and downloads share one data source and
/// focused text views never hijack the panel with an empty item list.
@MainActor
final class BrowserMacQuickLook: NSObject, QLPreviewPanelDataSource, QLPreviewPanelDelegate {
    // MARK: - Variables

    private(set) var items: [URL] = []
    private(set) var selectedIndex = 0
    private(set) var ownerTag: String?

    var acceptsControl: Bool { !items.isEmpty }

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
        if let host, let responder = host.firstResponder, responder !== host,
            responder.acceptsPreviewPanelControl(panel)
        {
            host.makeFirstResponder(nil)
        }
        panel.updateController()
        panel.dataSource = self
        panel.delegate = self
        panel.reloadData()
        panel.currentPreviewItemIndex = selectedIndex
        if !panel.isVisible {
            panel.makeKeyAndOrderFront(nil)
        } else {
            panel.refreshCurrentPreviewItem()
        }
    }

    func dismiss(tag: String? = nil) {
        if let tag, ownerTag != tag { return }
        items = []
        selectedIndex = 0
        ownerTag = nil
        guard let panel = QLPreviewPanel.shared(), panel.dataSource === self else { return }
        panel.orderOut(nil)
        panel.dataSource = nil
        panel.delegate = nil
    }

    // MARK: - Actions - Panel control

    func beginControl(of panel: QLPreviewPanel) {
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
