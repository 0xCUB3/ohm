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

    static let spaces = BrowserToolbarItem(
        name: "spaces", title: String(localized: "Spaces"), symbol: "circle.grid.2x2", showsViewInPalette: true,
        isShown: { $0.model.browser.spaceModels.count > 1 },
        view: { $0.host(OrbitSpacePickerView(model: $0.model)) },
        menu: { $0.menu(OrbitSpacePickerMenu(model: $0.model)) })
    static let sidebarSpaces = BrowserToolbarItem(
        name: BrowserToolbarArrangement.sidebarItems[0], title: String(localized: "Spaces"),
        symbol: "circle.grid.2x2", isShown: { $0.showsSidebar },
        view: { $0.host(OrbitSpacePickerView(model: $0.model, style: .sidebarHeader)) },
        menu: { $0.menu(OrbitSpacePickerMenu(model: $0.model)) })
    static let sidebar = BrowserToolbarItem(
        name: BrowserToolbarArrangement.sidebarToggle, title: String(localized: "Sidebar"), symbol: "sidebar.left",
        view: { $0.host(BrowserToolbarSidebarButton(state: $0)) }, perform: { $0.model.chrome.toggleSidebar() })
    static let history = BrowserToolbarItem(
        name: "history", title: String(localized: "Back/Forward"), symbol: "chevron.left",
        showsViewInPalette: true,
        view: { $0.host(BrowserToolbarHistory(model: $0.model)) },
        menu: { $0.menu(BrowserHistoryCommands(model: $0.model)) })
    static let blocking = BrowserToolbarItem(
        name: "blocking", title: String(localized: "Ad Blocker"), symbol: "shield.lefthalf.filled",
        isEnabled: { BrowserBlockingButton(model: $0.model).canAct },
        view: { $0.host(BrowserBlockingButton(model: $0.model)) },
        popover: Popover { state, close in
            state.popover { BrowserBlockingButton(model: state.model).popover(close: close) }
        })
    static let location = BrowserToolbarItem(
        name: BrowserToolbarArrangement.location, title: String(localized: "Smart Search Field"),
        symbol: "magnifyingglass",
        showsViewInPalette: true, view: { BrowserToolbarLocationHost(state: $0) },
        perform: { $0.commandActions.openLocation() })
    static let update = BrowserToolbarItem(
        name: BrowserToolbarArrangement.softwareUpdate, title: String(localized: "Software Update"),
        symbol: "arrow.up.circle",
        isShown: { $0.softwareUpdates?.showsIndicator == true },
        view: { $0.host(OrbitSoftwareUpdateButton(arrowEdge: .bottom)) },
        popover: Popover { state, _ in
            state.popover {
                if let softwareUpdates = state.softwareUpdates {
                    OrbitSoftwareUpdateButton().popover(for: softwareUpdates)
                }
            }
        })
    static let viewScreen = BrowserToolbarItem(
        name: BrowserToolbarArrangement.viewScreen, title: String(localized: "View Screen"), symbol: "display",
        isShown: { $0.model.canViewScreen(through: $0.ohm) },
        view: { $0.host(OrbitViewScreensButton()) },
        menu: { state in
            let macs = state.ohm?.intelligence?.deviceLink.pairedMacs ?? []
            return state.menu(OrbitViewScreensMenu(macs: macs))
        })
    static let downloads = BrowserToolbarItem(
        name: "downloads", title: String(localized: "Downloads"), symbol: "arrow.down.circle",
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
        name: "share", title: String(localized: "Share"), symbol: "square.and.arrow.up",
        help: String(localized: "Share"),
        isEnabled: { state in
            let actions = state.commandActions
            return !state.isLocked && actions.canPerform(.sharePage) && actions.commandPage?.live.documentURL != nil
        },
        perform: { $0.commandActions.perform(.sharePage) })
    static let activity = BrowserToolbarItem(
        name: "activity", title: String(localized: "Agent Activity"), symbol: "circle.dotted",
        liveTitle: {
            AgentTerminology.shared.clankerMode
                ? String(localized: "Clanker Activity") : String(localized: "Agent Activity")
        },
        isShown: { $0.canShowAsk && $0.activityButton.isShown },
        view: { $0.host(BrowserToolbarActivity(state: $0)) },
        popover: Popover(
            opens: { state in
                state.activityButton.press()
                return state.agentBeads.isPresented
            },
            content: { state, _ in state.popover { state.activityButton.popover } },
            closed: { $0.agentBeads.close() })
    )
    static let askTab = BrowserToolbarItem(
        name: "askTab", title: String(localized: "Open Agents in Tab"), symbol: askExpand.symbol,
        liveTitle: { AgentTerminology.shared.openInTab }, help: String(localized: "Open Agents in Tab"),
        isShown: { $0.hasAsk && !$0.model.isShowingAskSurface }, isEnabled: { $0.canShowAsk },
        perform: { $0.actions?.askTab() })
    static let ask = BrowserToolbarItem(
        name: BrowserToolbarArrangement.askToggle, title: String(localized: "Agents"), symbol: "sparkles",
        liveTitle: { AgentTerminology.shared.title }, showsViewInPalette: true, isShown: { $0.hasAsk },
        isEnabled: { $0.canUseAsk },
        view: { $0.host(BrowserToolbarAsk(state: $0)) },
        menu: { $0.menu(BrowserAskCommands(state: $0).labelStyle(.titleAndIcon)) })
    static let newTab = BrowserToolbarItem(
        name: "newTab", title: String(localized: "New Tab"), symbol: "plus", isEnabled: { !$0.isLocked },
        view: { $0.host(BrowserToolbarNewTabButton(state: $0)) }, perform: { $0.model.openNewTab() })
    static let askHistory = BrowserToolbarItem(
        name: BrowserToolbarArrangement.askItems[0], title: String(localized: "Recent Chats"),
        symbol: "clock.arrow.circlepath", isShown: { $0.canShowAsk },
        revision: { $0.askHeader.contentRevision },
        view: { $0.askHeader.content?.history() ?? NSView() },
        popover: Popover { state, _ in state.askHeader.content?.threads() ?? NSViewController() })
    static let askNew = BrowserToolbarItem(
        name: BrowserToolbarArrangement.askItems[1], title: String(localized: "New Chat"), symbol: "square.and.pencil",
        help: String(localized: "New Chat"), perform: { $0.askHeader.content?.newThread() })
    static let askExpand = BrowserToolbarItem(
        name: BrowserToolbarArrangement.askExpand, title: String(localized: "Open in Tab"),
        symbol: "arrow.up.left.and.arrow.down.right", help: String(localized: "Open in Tab"),
        perform: { $0.actions?.askTab() })
    static let askMore = BrowserToolbarItem(
        name: BrowserToolbarArrangement.askItems[3], title: String(localized: "More actions"), symbol: "ellipsis",
        help: String(localized: "More actions"), isEnabled: { $0.activeDrawerThreadID != nil },
        revision: { $0.askHeader.contentRevision },
        menu: { $0.askHeader.content?.actions() ?? NSMenu() })

    static let all = [
        sidebarSpaces, sidebar, spaces, history, blocking, location, update, viewScreen, downloads, share, activity,
        askTab, ask, newTab, askHistory, askNew, askExpand, askMore,
    ]
    /// The items that come and go by themselves, and are no part of the person's order.
    static let transient = [update, viewScreen]

    // MARK: - Variables

    let name: String
    let title: String
    let symbol: String
    var liveTitle: (@MainActor () -> String)?
    var icon: (@MainActor (BrowserToolbarState) -> NSImage?)?
    var help: String?
    /// Whether the customization palette draws the item as the toolbar does, rather than its symbol.
    var showsViewInPalette = false
    var isShown: @MainActor (BrowserToolbarState) -> Bool = { _ in true }
    var isEnabled: @MainActor (BrowserToolbarState) -> Bool = { _ in true }
    /// Which state the view and the menu are made from, where that comes later than the item or is replaced.
    var revision: @MainActor (BrowserToolbarState) -> Int = { _ in 0 }
    var view: (@MainActor (BrowserToolbarState) -> NSView)?
    var menu: (@MainActor (BrowserToolbarState) -> NSMenu)?
    var popover: Popover?
    var perform: (@MainActor (BrowserToolbarState) -> Void)?

    // MARK: - Initializers

    /// The item called `name`: one of Ohm's own, or the icon of an extension the shown Space has on.
    static func named(_ name: String, in state: BrowserToolbarState) -> BrowserToolbarItem? {
        if let item = all.first(where: { $0.name == name }) { return item }
        let extensions = state.extensions
        guard let item = extensions.items.first(where: { $0.id == name }) else { return nil }
        return BrowserToolbarItem(
            name: name, title: extensions.title(of: item), symbol: "puzzlepiece.extension",
            icon: { $0.extensions.icon(for: item) }, showsViewInPalette: true,
            view: { $0.host($0.extensions.button(for: item)) },
            menu: { $0.menu(WebKitExtensionOverflowMenu(actions: $0.extensions, item: item)) },
            perform: { $0.extensions.perform(item) })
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
        // The address field draws its own glass, which Compact tabs change the size of and no neighbor shares. The Space
        // above the sidebar has none.
        if [BrowserToolbarArrangement.location, Self.sidebarSpaces.name].contains(name) { item.isBordered = false }
        item.label = title
        item.paletteLabel = title
        item.menuFormRepresentation = overflowItem(for: toolbar)
        refreshTitle(of: item)
        if name == BrowserToolbarArrangement.location || BrowserToolbarArrangement.askItems.contains(name) {
            item.visibilityPriority = .high
        }
        // Last in line, it would be the first in the overflow menu, and it stays as Ask's pane moves.
        if name == BrowserToolbarArrangement.askToggle { item.visibilityPriority = .init(rawValue: 500) }
        return item
    }

    /// Makes what `item` shows again, from what `state` has by now.
    func remake(_ item: NSToolbarItem, in state: BrowserToolbarState) {
        if let view {
            item.view = view(state)
        } else if let menu {
            (item as? NSMenuToolbarItem)?.menu = menu(state)
        }
        item.menuFormRepresentation?.submenu = nil
    }

    func refreshTitle(of item: NSToolbarItem) {
        guard let label = liveTitle?(), item.label != label else { return }
        item.label = label
        item.paletteLabel = label
        if help != nil { item.toolTip = label }
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
        if item.view == nil { item.image = image }
        item.menuFormRepresentation?.title = label
        item.menuFormRepresentation?.image = image
        item.menuFormRepresentation?.submenu = nil
    }

    private func overflowItem(for toolbar: BrowserWindowToolbar) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: #selector(BrowserWindowToolbar.press), keyEquivalent: "")
        item.target = toolbar
        item.representedObject = name
        item.image = overflowImage(in: toolbar.state)
        return item
    }

    func overflowImage(in state: BrowserToolbarState) -> NSImage? {
        icon?(state) ?? NSImage(systemSymbolName: symbol, accessibilityDescription: title)
    }

    /// The toolbar can overflow before the extension finishes loading its artwork.
    func fill(_ item: NSMenuItem, in state: BrowserToolbarState) {
        if icon != nil || item.image == nil { item.image = overflowImage(in: state) }
        if item.submenu == nil { item.submenu = menu?(state) }
    }
}
