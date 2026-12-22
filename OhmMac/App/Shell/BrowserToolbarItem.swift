import AppKit
import SwiftUI

/// One item of the browser's toolbar: how it looks, when it shows, and what it does in the toolbar and in
/// the menu of what a narrow window has no room for.
@MainActor
struct BrowserToolbarItem {
    // MARK: - Types

    /// What an item shows from the overflow menu, where its own view is in no window to show it from.
    struct Popover {
        /// Prepares it, and answers whether there is one to show.
        var opens: @MainActor (BrowserToolbarState) -> Bool = { _ in true }
        let content: @MainActor (BrowserToolbarState, _ close: @escaping @MainActor () -> Void) -> NSViewController
        var closed: @MainActor (BrowserToolbarState) -> Void = { _ in }
    }

    // MARK: - Static Variables

    static let sidebar = BrowserToolbarItem(
        "sidebar", String(localized: "Sidebar"), symbol: "sidebar.left",
        view: { $0.host(BrowserToolbarSidebarButton(state: $0)) }, perform: { $0.actions?.toggleSidebar() })
    static let spaces = BrowserToolbarItem(
        "spaces", String(localized: "Spaces"), symbol: "circle.grid.2x2", showsViewInPalette: true,
        isShown: { $0.model.browser.spaceModels.count > 1 && !($0.showsSidebar && $0.hasSidebar) },
        view: { $0.host(OrbitSpacePickerView(model: $0.model)) },
        menu: { $0.menu(OrbitSpacePickerMenu(model: $0.model)) })
    static let history = BrowserToolbarItem(
        "history", String(localized: "Back/Forward"), symbol: "chevron.left",
        showsViewInPalette: true,
        view: { $0.host(BrowserToolbarHistory(model: $0.model)) },
        menu: { $0.menu(BrowserHistoryCommands(model: $0.model)) })
    static let blocking = BrowserToolbarItem(
        "blocking", String(localized: "Ad Blocker"), symbol: "shield.lefthalf.filled",
        isEnabled: { BrowserBlockingButton(model: $0.model).canAct },
        view: { $0.host(BrowserBlockingButton(model: $0.model)) },
        popover: Popover { state, close in
            state.popover { BrowserBlockingButton(model: state.model).popover(close: close) }
        })
    static let location = BrowserToolbarItem(
        BrowserToolbarArrangement.location, String(localized: "Smart Search Field"), symbol: "magnifyingglass",
        showsViewInPalette: true, view: { BrowserToolbarLocationHost(state: $0) },
        perform: { $0.model.chrome.openLocation() })
    static let downloads = BrowserToolbarItem(
        "downloads", String(localized: "Downloads"), symbol: "arrow.down.circle",
        isShown: { OrbitDownloadsButton(model: $0.model).isShown },
        view: { $0.host(OrbitDownloadsButton(model: $0.model)) },
        popover: Popover(
            opens: { state in
                state.model.chrome.isDownloadsPresented = !state.isLocked
                return !state.isLocked
            },
            content: { state, _ in state.popover { OrbitDownloadsButton(model: state.model).popover } },
            closed: { $0.model.chrome.isDownloadsPresented = false }))
    static let share = BrowserToolbarItem(
        "share", String(localized: "Share"), symbol: "square.and.arrow.up", help: String(localized: "Share"),
        isEnabled: { state in
            let actions = state.commandActions
            return !state.isLocked && actions.canPerform(.sharePage) && actions.commandPage?.linkToCopy != nil
        },
        perform: { $0.commandActions.perform(.sharePage) })
    static let activity = BrowserToolbarItem(
        "activity", String(localized: "Ask Activity"), symbol: "circle.dotted",
        isShown: { $0.canShowAsk && $0.activityButton.isShown },
        view: { $0.host(BrowserToolbarActivity(state: $0)) },
        popover: Popover(
            opens: { state in
                state.activityButton.press()
                return state.agentBeads.isCardPresented
            },
            content: { state, _ in state.popover { state.activityButton.popover } },
            closed: { $0.agentBeads.closeCard() })
    )
    static let askTab = BrowserToolbarItem(
        "askTab", String(localized: "Open Ask in Tab"), symbol: "sparkles", help: String(localized: "Open Ask in Tab"),
        isShown: { $0.hasAsk }, isEnabled: { $0.canShowAsk }, perform: { $0.actions?.askTab() })
    static let ask = BrowserToolbarItem(
        BrowserToolbarArrangement.askToggle, String(localized: "Ask"), symbol: "sidebar.right",
        help: String(localized: "Toggle Ask Sidebar (⌥⌘A)"), isShown: { $0.hasAsk }, isEnabled: { $0.canShowAsk },
        perform: { $0.actions?.ask() })
    static let newTab = BrowserToolbarItem(
        "newTab", String(localized: "New Tab"), symbol: "plus", isEnabled: { !$0.isLocked },
        perform: { $0.model.openNewTab() })
    static let askHistory = BrowserToolbarItem(
        BrowserToolbarArrangement.askItems[0], String(localized: "Recent Chats"),
        symbol: "clock.arrow.circlepath", isShown: { $0.canShowAsk },
        view: { $0.askHeader.content?.history() ?? NSView() },
        popover: Popover { state, _ in state.askHeader.content?.threads() ?? NSViewController() })
    static let askNew = BrowserToolbarItem(
        BrowserToolbarArrangement.askItems[1], String(localized: "New Chat"), symbol: "square.and.pencil",
        help: String(localized: "New Chat"), perform: { $0.askHeader.content?.newThread() })
    static let askMore = BrowserToolbarItem(
        BrowserToolbarArrangement.askItems[2], String(localized: "More actions"), symbol: "ellipsis",
        help: String(localized: "More actions"), isEnabled: { $0.askHeader.threadID != nil },
        menu: { $0.askHeader.content?.actions() ?? NSMenu() })

    static let all = [
        sidebar, spaces, history, blocking, location, downloads, share, activity, askTab, ask, newTab, askHistory,
        askNew, askMore,
    ]

    // MARK: - Variables

    let name: String
    let title: String
    let symbol: String
    let help: String?
    /// Whether the customization palette draws the item as the toolbar does, rather than its symbol.
    let showsViewInPalette: Bool
    let isShown: @MainActor (BrowserToolbarState) -> Bool
    let isEnabled: @MainActor (BrowserToolbarState) -> Bool
    private let view: (@MainActor (BrowserToolbarState) -> NSView)?
    private let menu: (@MainActor (BrowserToolbarState) -> NSMenu)?
    let popover: Popover?
    let perform: (@MainActor (BrowserToolbarState) -> Void)?

    // MARK: - Initializers

    private init(
        _ name: String, _ title: String, symbol: String, help: String? = nil,
        showsViewInPalette: Bool = false, isShown: @escaping @MainActor (BrowserToolbarState) -> Bool = { _ in true },
        isEnabled: @escaping @MainActor (BrowserToolbarState) -> Bool = { _ in true },
        view: (@MainActor (BrowserToolbarState) -> NSView)? = nil,
        menu: (@MainActor (BrowserToolbarState) -> NSMenu)? = nil, popover: Popover? = nil,
        perform: (@MainActor (BrowserToolbarState) -> Void)? = nil
    ) {
        self.name = name
        self.title = title
        self.symbol = symbol
        self.help = help
        self.showsViewInPalette = showsViewInPalette
        self.isShown = isShown
        self.isEnabled = isEnabled
        self.view = view
        self.menu = menu
        self.popover = popover
        self.perform = perform
    }

    /// The item called `name`: one of Ohm's own, or the icon of an extension the shown Space has on.
    static func named(_ name: String, in state: BrowserToolbarState) -> BrowserToolbarItem? {
        if let item = all.first(where: { $0.name == name }) { return item }
        let extensions = state.extensions
        guard let item = extensions.items.first(where: { $0.id == name }) else { return nil }
        return BrowserToolbarItem(
            name, extensions.title(of: item), symbol: "puzzlepiece.extension", showsViewInPalette: true,
            view: { $0.host($0.extensions.button(for: item)) }, perform: { $0.extensions.perform(item) })
    }

    // MARK: - Actions - Toolbar

    /// The item as `toolbar` shows it, or as its customization palette offers it.
    func make(for toolbar: BrowserWindowToolbar, inPalette: Bool) -> NSToolbarItem {
        let identifier = NSToolbarItem.Identifier(name)
        let item: NSToolbarItem
        if let view, !inPalette || showsViewInPalette {
            item = NSToolbarItem(itemIdentifier: identifier)
            item.view = view(toolbar.state)
        } else if view == nil, let menu {
            let menuItem = NSMenuToolbarItem(itemIdentifier: identifier)
            menuItem.showsIndicator = false
            menuItem.menu = menu(toolbar.state)
            item = menuItem
        } else {
            item = NSToolbarItem(itemIdentifier: identifier)
            item.target = toolbar
            item.action = #selector(BrowserWindowToolbar.press)
        }
        if item.view == nil {
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
            item.isBordered = true
            item.toolTip = help
            // The toolbar follows the state its items show, which AppKit would otherwise answer for.
            item.autovalidates = false
        }
        // The address field draws its own glass, which Compact tabs change the size of and no neighbor shares.
        if name == BrowserToolbarArrangement.location { item.isBordered = false }
        item.label = title
        item.paletteLabel = title
        item.menuFormRepresentation = overflowItem(for: toolbar)
        if name == BrowserToolbarArrangement.location || BrowserToolbarArrangement.askItems.contains(name) {
            item.visibilityPriority = .high
        }
        // Last in line, it would be the first in the overflow menu, and either pane's button stays as panes move.
        if [BrowserToolbarArrangement.askToggle, Self.sidebar.name].contains(name) {
            item.visibilityPriority = .init(rawValue: 500)
        }
        return item
    }

    private func overflowItem(for toolbar: BrowserWindowToolbar) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: #selector(BrowserWindowToolbar.press), keyEquivalent: "")
        item.target = toolbar
        item.representedObject = name
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        item.submenu = menu?(toolbar.state)
        return item
    }
}
