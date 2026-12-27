import AppKit
import SwiftUI

/// What a toolbar item shows when a narrow window has it in the overflow menu, pointing at that menu.
@MainActor
final class BrowserToolbarPopover: NSObject, NSPopoverDelegate {
    // MARK: - Types

    /// Made in the popover, so it follows what it shows.
    struct Content<Shown: View>: View {
        @ViewBuilder let content: () -> Shown

        var body: some View {
            content()
                .background { Color(nsColor: .windowBackgroundColor).ignoresSafeArea() }
        }
    }

    // MARK: - Variables

    let name: String
    private let popover = NSPopover()
    private let closed: @MainActor () -> Void

    // MARK: - Initializers

    init(
        _ kind: BrowserToolbarItem.Popover, of item: NSToolbarItem, state: BrowserToolbarState,
        closed: @escaping @MainActor () -> Void
    ) {
        name = item.itemIdentifier.rawValue
        self.closed = {
            kind.closed(state)
            closed()
        }
        super.init()
        popover.contentViewController = kind.content(state) { [weak popover] in popover?.close() }
        popover.behavior = .transient
        popover.delegate = self
        popover.show(relativeTo: item)
    }

    // MARK: - Actions - Closing

    func close() { popover.close() }

    // MARK: - NSPopoverDelegate

    func popoverDidClose(_ notification: Notification) { closed() }
}
