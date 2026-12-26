import AppKit

extension NSMenu {
    // MARK: - Actions - WebKit items

    func webKitItem(_ identifier: NSUserInterfaceItemIdentifier) -> NSMenuItem? {
        items.first { $0.identifier == identifier }
    }

    func removeWebKitItems(_ identifiers: NSUserInterfaceItemIdentifier...) {
        for item in items where item.identifier.map(identifiers.contains) == true { removeItem(item) }
    }

    /// Has WebKit's `identifier` item run Ohm's `action` on `url`, or drops the item when there is no address for it.
    func rebindWebKitItem(
        _ identifier: NSUserInterfaceItemIdentifier, to url: URL?, target: AnyObject, action: Selector
    ) {
        guard let url else { return removeWebKitItems(identifier) }
        for item in items where item.identifier == identifier {
            item.target = target
            item.action = action
            item.representedObject = url
        }
    }

    /// Names a WebKit new-window item for where Ohm opens it, keeping its action and shortcut.
    @discardableResult
    func renameWebKitItem(_ identifier: NSUserInterfaceItemIdentifier, _ title: String, symbol: String) -> NSMenuItem? {
        guard let item = webKitItem(identifier) else { return nil }
        item.title = title
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        return item
    }
}
