import AppKit
import Observation
import SwiftUI

/// The application's AppKit menu bar, laid out from `ShortcutMenu` around AppKit's application, Edit, Window,
/// and Help menus. Visibility follows the engines offered by the read model.
@MainActor
final class BrowserMacMenuBar: NSObject, NSMenuDelegate, NSMenuItemValidation {
    // MARK: - Types

    private struct HistoryMenuEntry {
        let url: URL
        let assignment: BrowserSpaceRuntimeAssignment
    }

    private struct ClosedTabMenuEntry {
        let tabID: UUID
        let assignment: BrowserSpaceRuntimeAssignment
    }

    // MARK: - Static Variables

    /// Safari's keys for Use Selection for Find, which Ohm also gives Open Next Extension. Text selected on the page
    /// decides between them.
    private static let selectionShortcut = BrowserShortcut(key: .character("e"), modifiers: .command)

    // MARK: - Variables

    private unowned let shell: BrowserMacShell
    private let shortcuts: BrowserShortcutStore
    private let state: CoreState
    private var commandItems: [(command: ShortcutCommand, item: NSMenuItem, title: String)] = []
    private var applicationItems: [(action: BrowserMacApplicationAction, item: NSMenuItem)] = []
    private var commandMenus: [NSMenu] = []
    /// The item that shows the keys of Use Selection for Find, and the hidden one before it that answers them.
    private var selectionItems: [NSMenuItem] = []
    private weak var deviceSimulatorItem: NSMenuItem?
    private weak var viewScreenMenu: NSMenu?
    private weak var pageMenu: NSMenu?
    private var pageItems: [NSMenuItem] = []
    /// Kept whole, since the menu SwiftUI fills is what keeps its items current.
    private lazy var readerAppearanceItem: NSMenuItem = {
        let item = NSMenuItem(title: String(localized: "Reader Appearance"), action: nil, keyEquivalent: "")
        item.image = NSImage(systemSymbolName: "textformat.size", accessibilityDescription: nil)
        item.submenu = NSHostingMenu(rootView: BrowserReaderAppearanceItems())
        return item
    }()
    private weak var historyMenu: NSMenu?
    private weak var recentlyClosedMenu: NSMenu?
    private var recentHistoryItems: [NSMenuItem] = []
    /// Symbols converted to images only when their menu first opens.
    private var pendingSymbols: [ObjectIdentifier: String] = [:]

    // MARK: - Initializers

    init(shell: BrowserMacShell, shortcuts: BrowserShortcutStore, state: CoreState) {
        (self.shell, self.shortcuts, self.state) = (shell, shortcuts, state)
    }

    // MARK: - Actions - Installation

    func install() {
        let bar = BrowserMacMainMenu()
        bar.shell = shell
        applicationMenu(in: bar)
        for menu in ShortcutMenu.all {
            let items = submenu(String(localized: menu.title), in: bar)
            let groups: [[ShortcutCommand]]
            if menu == .page {
                pageMenu = items
                let editFind: Set<ShortcutCommand> = [.findInPage, .findNext, .findPrevious]
                groups = menu.groups.map { $0.filter { !editFind.contains($0) } }.filter { !$0.isEmpty }
            } else {
                groups = menu.groups
            }
            commands(groups, in: items)
            if menu == .view {
                items.addItem(.separator())
                let deviceItem = makeItem(
                    String(localized: "Device Simulator"), #selector(toggleDeviceSimulator(_:)),
                    key: "d", modifiers: [.command, .shift], symbol: "iphone")
                deviceSimulatorItem = deviceItem
                items.addItem(deviceItem)
                viewScreenMenu = submenu(String(localized: "View Screen"), in: items, symbol: "display")
                viewScreenMenu?.autoenablesItems = false
                items.addItem(.separator())
                standard(
                    String(localized: "Customize Toolbar…"), #selector(NSWindow.runToolbarCustomizationPalette(_:)),
                    in: items, symbol: "slider.horizontal.below.rectangle")
                items.addItem(
                    makeItem(
                        String(localized: "Always Show Toolbar in Full Screen"), #selector(toggleFullScreenToolbar(_:)),
                        symbol: "rectangle.topthird.inset.filled"))
                standard(
                    String(localized: "Enter Full Screen"), #selector(NSWindow.toggleFullScreen(_:)),
                    key: "f", modifiers: [.command, .control], in: items, symbol: "arrow.up.left.and.arrow.down.right")
            }
            if menu == .file { editMenu(in: bar) }
            if menu == .navigate { historySubmenu(in: bar) }
        }
        windowMenu(in: bar)
        let help = submenu(String(localized: "Help"), in: bar)
        applicationItem(.reportProblem, in: help)
        NSApp.helpMenu = help
        NSApp.mainMenu = bar
        observeReadModel()
    }

    private func applicationMenu(in bar: NSMenu) {
        let app = submenu(ProductIdentity.name, in: bar)
        applicationItem(.about, in: app)
        applicationItem(.updates, in: app)
        app.addItem(.separator())
        applicationItem(.settings, in: app)
        applicationItem(.passwords, in: app)
        applicationItem(.commandLineAgents, in: app)
        NSApp.servicesMenu = submenu(String(localized: "Services"), in: app)
        app.addItem(.separator())
        standard(String(localized: "Hide Ohm"), #selector(NSApplication.hide(_:)), key: "h", in: app, target: NSApp)
        standard(
            String(localized: "Hide Others"), #selector(NSApplication.hideOtherApplications(_:)),
            key: "h", modifiers: [.command, .option], in: app, target: NSApp)
        standard(
            String(localized: "Show All"), #selector(NSApplication.unhideAllApplications(_:)), in: app, target: NSApp)
        app.addItem(.separator())
        standard(
            String(localized: "Quit Ohm"), #selector(quit(_:)), key: "q", in: app, target: self, symbol: "power")
    }

    private func editMenu(in bar: BrowserMacMainMenu) {
        let edit = submenu(String(localized: "Edit"), in: bar)
        bar.editMenu = edit
        standard(String(localized: "Undo"), BrowserMacWindowUndo.undo, key: "z", in: edit, target: self)
        standard(
            String(localized: "Redo"), BrowserMacWindowUndo.redo, key: "z", modifiers: [.command, .shift],
            in: edit, target: self)
        edit.addItem(.separator())
        standard(String(localized: "Cut"), #selector(NSText.cut(_:)), key: "x", in: edit)
        standard(String(localized: "Copy"), #selector(NSText.copy(_:)), key: "c", in: edit)
        standard(String(localized: "Paste"), #selector(NSText.paste(_:)), key: "v", in: edit)
        let pasteAsPlainText = makeItem(
            String(localized: "Paste and Match Style"), #selector(pasteAsPlainText(_:)), key: "v",
            modifiers: [.command, .option, .shift], symbol: "clipboard")
        edit.addItem(pasteAsPlainText)
        // ⇧⌘V pastes without formatting too, the shortcut many people know for it.
        let alias = NSMenuItem(title: pasteAsPlainText.title, action: pasteAsPlainText.action, keyEquivalent: "v")
        alias.target = self
        alias.keyEquivalentModifierMask = [.command, .shift]
        bar.aliases.addItem(alias)
        standard(String(localized: "Delete"), #selector(NSText.delete(_:)), in: edit)
        standard(String(localized: "Select All"), #selector(NSText.selectAll(_:)), key: "a", in: edit)
        edit.addItem(.separator())
        textItems(in: edit)
    }

    private func historySubmenu(in bar: NSMenu) {
        let menu = submenu(String(localized: "History"), in: bar)
        historyMenu = menu
        menu.addItem(makeItem(String(localized: "Show History"), #selector(showHistory(_:)), symbol: "clock"))
        recentlyClosedMenu = submenu(
            String(localized: "Recently Closed"), in: menu, symbol: "clock.arrow.circlepath")
    }

    private func windowMenu(in bar: NSMenu) {
        let window = submenu(String(localized: "Window"), in: bar)
        standard(String(localized: "Minimize"), #selector(NSWindow.performMiniaturize(_:)), key: "m", in: window)
        standard(String(localized: "Zoom"), #selector(NSWindow.performZoom(_:)), in: window)
        window.addItem(
            makeItem(
                String(localized: "Enter Picture in Picture"), #selector(togglePictureInPicture(_:)),
                symbol: "pip.enter"))
        window.addItem(.separator())
        window.addItem(
            makeItem(
                String(localized: "Move Tab to New Window"), #selector(moveTabToNewWindow(_:)),
                symbol: "macwindow.badge.plus"))
        window.addItem(.separator())
        standard(
            String(localized: "Bring All to Front"), #selector(NSApplication.arrangeInFront(_:)),
            in: window, target: NSApp)
        NSApp.windowsMenu = window
    }

    // MARK: - Actions - Menus

    func menuNeedsUpdate(_ menu: NSMenu) {
        loadSymbols(in: menu)
        if menu === pageMenu { refreshPageRows() }
        if menu === viewScreenMenu { refreshLinkedMacs(in: menu) }
        if menu === historyMenu { refreshRecentHistory() }
        if menu === recentlyClosedMenu { refreshRecentlyClosed(in: menu) }
        refreshBindings()
        refreshOffers()
        refreshTitles(in: menu)
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if let command = item.representedObject as? ShortcutCommand {
            if Self.isAICommand(command) && !OhmAIFeatures.shared.isEnabled { return false }
            item.state = shell.actions(for: command)?.isOn(command) == true ? .on : .off
            return shell.canPerform(command)
        }
        if let action = item.representedObject as? BrowserMacApplicationAction {
            if action == .commandLineAgents && !OhmAIFeatures.shared.isEnabled { return false }
            item.title = action.title(in: shell)
            return action.isEnabled(in: shell)
        }
        if item.action == #selector(toggleFullScreenToolbar(_:)) {
            item.state = BrowserMacWindowController.alwaysShowsToolbar ? .on : .off
            return true
        }
        if item.action == #selector(togglePictureInPicture(_:)) {
            let controller = shell.pageActions?.pictureInPicture
            item.title = controller?.commandTitle ?? String(localized: "Enter Picture in Picture")
            item.image = NSImage(
                systemSymbolName: controller?.commandSymbol ?? "pip.enter", accessibilityDescription: nil)
            return controller?.canTogglePictureInPicture == true
        }
        if item.action == #selector(moveTabToNewWindow(_:)) { return tabWindowMove?.isAvailable == true }
        if item.action == #selector(toggleDeviceSimulator(_:)) { return OhmAIFeatures.shared.isEnabled }
        if item.action == #selector(useSelectionForFind(_:)) {
            return findBarText != nil || shell.canPerform(.findInPage)
        }
        if item.action == #selector(pasteAsPlainText(_:)) {
            return BrowserPlainTextPaste(for: focusedResponder, validating: item) != nil
        }
        if item.action == BrowserMacWindowUndo.undo || item.action == BrowserMacWindowUndo.redo {
            return validateUndo(item)
        }
        return true
    }

    private func validateUndo(_ item: NSMenuItem) -> Bool {
        if let windowUndo = BrowserMacWindowUndo(item.action, in: NSApp.keyWindow) {
            item.title = windowUndo.title
            return true
        }
        item.title = item.action == BrowserMacWindowUndo.redo ? String(localized: "Redo") : String(localized: "Undo")
        guard let action = item.action, let target = NSApp.target(forAction: action, to: nil, from: item) else {
            return false
        }
        if let validating = target as? NSMenuItemValidation { return validating.validateMenuItem(item) }
        if let validating = target as? NSUserInterfaceValidations { return validating.validateUserInterfaceItem(item) }
        return true
    }

    @objc private func toggleFullScreenToolbar(_ item: NSMenuItem) {
        BrowserMacWindowController.alwaysShowsToolbar.toggle()
    }

    @objc private func togglePictureInPicture(_ item: NSMenuItem) {
        shell.pageActions?.togglePictureInPicture()
    }

    /// The move of the tab the key window shows to a window of its own.
    private var tabWindowMove: OrbitTabWindowMove? {
        guard !shell.isQuitting, NSApp.modalWindow == nil, NSApp.keyWindow?.attachedSheet == nil,
            let actions = shell.activeActions, let space = actions.browser.shownSpace,
            !actions.spaceAccess.isLocked(space), let tab = actions.browser.shownTab
        else { return nil }
        return OrbitTabWindowMove(
            tab: tab, space: space, openTabs: OrbitTabActions.openTabs(in: space, browser: actions.browser),
            browser: actions.browser, pages: actions.pages, windows: actions.windows)
    }

    @objc private func moveTabToNewWindow(_ item: NSMenuItem) { tabWindowMove?.perform() }

    @objc private func quit(_ item: NSMenuItem) { shell.confirmPersonsQuit() }

    @objc private func toggleDeviceSimulator(_ item: NSMenuItem) {
        guard OhmAIFeatures.shared.isEnabled else { return }
        shell.windows?.frontContext?.chrome.shellRequest = .toggleDeviceDock
    }

    @objc private func runCommand(_ item: NSMenuItem) {
        guard let command = item.representedObject as? ShortcutCommand else { return }
        shell.perform(command)
    }

    @objc private func undo(_ item: NSMenuItem) { undoOrRedo(item) }
    @objc private func redo(_ item: NSMenuItem) { undoOrRedo(item) }

    private func undoOrRedo(_ item: NSMenuItem) {
        if let windowUndo = BrowserMacWindowUndo(item.action, in: NSApp.keyWindow) {
            windowUndo.perform()
        } else if let action = item.action {
            NSApp.sendAction(action, to: nil, from: item)
        }
    }

    @objc private func pasteAsPlainText(_ item: NSMenuItem) {
        BrowserPlainTextPaste(for: focusedResponder)?.perform()
    }

    @objc private func useSelectionForFind(_ item: NSMenuItem) {
        if let findBarText {
            findBarText.performTextFinderAction(item)
        } else {
            Task { await findPageSelection() }
        }
    }

    /// Answers the keys whether or not anything is selected, since AppKit drops keys whose first item is disabled.
    /// Without a selection they run the command that has them.
    @objc private func pressSelectionShortcut(_ item: NSMenuItem) {
        if let findBarText {
            findBarText.performTextFinderAction(item)
            return
        }
        Task {
            if await findPageSelection() { return }
            guard
                let command = shortcuts.command(for: Self.selectionShortcut, isEnabled: { shell.canPerform($0) })
            else { return }
            shell.perform(command)
        }
    }

    @discardableResult
    private func findPageSelection() async -> Bool {
        guard shell.canPerform(.findInPage), let page = shell.pageActions?.commandPage else { return false }
        return await page.useSelectionForFind()
    }

    /// Focused text of Ohm's own with a find bar, which takes its selection itself.
    private var findBarText: NSTextView? {
        guard let text = focusedResponder as? NSTextView, text.usesFindBar, text.selectedRange().length > 0,
            shell.activeActions?.browser.isPrivateBrowsing != true
        else { return nil }
        return text
    }

    private var focusedResponder: NSResponder? { (NSApp.keyWindow ?? NSApp.mainWindow)?.firstResponder }

    @objc private func runApplicationAction(_ item: NSMenuItem) {
        (item.representedObject as? BrowserMacApplicationAction)?.perform(in: shell)
    }

    @objc private func chooseEngine(_ item: NSMenuItem) {
        guard let choice = item.representedObject as? MenuChoice else { return }
        shell.pageActions?.chooseEngine(choice)
    }

    /// Resolve again on selection in case the window or Space changed while the menu was open.
    private var browsingContext: (actions: BrowserCommandActions, space: SpaceModel)? {
        guard !shell.isQuitting, NSApp.modalWindow == nil, NSApp.keyWindow?.attachedSheet == nil,
            let actions = shell.activeActions, !actions.browser.isPrivateBrowsing,
            let space = actions.browser.shownSpace, !actions.spaceAccess.isLocked(space)
        else { return nil }
        return (actions, space)
    }

    // MARK: - Actions - Screen sharing

    private func refreshLinkedMacs(in menu: NSMenu) {
        // AppKit also updates menus to match keys, which reads no images and must not make Ohm's intelligence.
        let isOpening = menu.propertiesToUpdate.contains(.propertyItemImage)
        menu.removeAllItems()
        if let actions = shell.activeActions {
            if actions.browser.isPrivateBrowsing {
                return placeholder(
                    String(localized: "Unavailable in Private Browsing"), symbol: "hand.raised", in: menu)
            }
            if let space = actions.browser.shownSpace, actions.spaceAccess.isLocked(space) {
                return placeholder(String(localized: "Unlock Space to View Screen"), symbol: "lock", in: menu)
            }
        }
        // Never enumerate linked Mac names when no unlocked regular browser window is active (including Private
        // Quick Windows, sheets, or modal dialogs).
        guard browsingContext != nil else {
            return placeholder(String(localized: "Unavailable in This Window"), symbol: "macwindow", in: menu)
        }
        if isOpening { activateLinkedMacs() }
        for mac in shell.pairedMacs {
            let item = NSMenuItem(title: mac.name, action: #selector(viewScreen(_:)), keyEquivalent: "")
            item.image = NSImage(systemSymbolName: mac.symbol, accessibilityDescription: nil)
            item.target = self
            item.representedObject = mac.id
            item.isEnabled = mac.isReachable
            menu.addItem(item)
        }
        if menu.items.isEmpty { placeholder(String(localized: "No Linked Macs"), symbol: "desktopcomputer", in: menu) }
    }

    /// Makes Ohm's intelligence when AI is enabled and this Mac is linked with any device.
    private func activateLinkedMacs() {
        shell.application?.ohm.activateIfLinked()
    }

    @objc private func viewScreen(_ item: NSMenuItem) {
        guard let id = item.representedObject as? UUID, let (actions, _) = browsingContext else { return }
        activateLinkedMacs()
        guard let mac = shell.pairedMacs.first(where: { $0.id == id && $0.isReachable }) else { return }
        actions.chrome.dismissCommandPalette()
        shell.application?.ohm.intelligence?.ask.takeover.viewScreen(
            of: mac.id, named: mac.name, in: actions.browser.windowID)
    }

    // MARK: - Actions - History

    @objc private func showHistory(_ item: NSMenuItem) { shell.perform(.showHistory) }

    @objc private func openHistoryItem(_ item: NSMenuItem) {
        guard let entry = item.representedObject as? HistoryMenuEntry, let (actions, space) = browsingContext,
            entry.assignment == BrowserSpaceRuntimeAssignment(space: space)
        else { return }
        let browser = actions.browser
        actions.chrome.dismissCommandPalette()
        if NSEvent.modifierFlags.contains(.command) {
            _ = browser.openBackgroundTab(url: entry.url, in: space.id)
            return
        }
        if let tab = browser.shownTab {
            if tab.surface.showsPage {
                actions.pages.select()
                _ = actions.pages.load(entry.url)
                return
            }
            if browser.navigateSelectedTab(to: entry.url.absoluteString) {
                actions.pages.select()
                return
            }
        }
        if browser.openNewTab(url: entry.url, matching: entry.assignment) != nil { actions.pages.select() }
    }

    @objc private func restoreClosedTab(_ item: NSMenuItem) {
        guard let entry = item.representedObject as? ClosedTabMenuEntry, let (actions, space) = browsingContext,
            entry.assignment == BrowserSpaceRuntimeAssignment(space: space),
            actions.browser.restoreArchivedTab(entry.tabID, matching: entry.assignment)
        else { return }
        actions.chrome.dismissCommandPalette()
        actions.pages.select()
    }

    private func refreshRecentlyClosed(in menu: NSMenu) {
        menu.removeAllItems()
        if let (_, space) = browsingContext {
            let assignment = BrowserSpaceRuntimeAssignment(space: space)
            for entry in space.archive.recentlyClosed.prefix(10) {
                let item = NSMenuItem(
                    title: entry.tab.displayTitle, action: #selector(restoreClosedTab(_:)), keyEquivalent: "")
                setMenuIcon(state.favicons.icon(of: entry.tab.id), on: item)
                item.target = self
                item.representedObject = ClosedTabMenuEntry(tabID: entry.tab.id, assignment: assignment)
                menu.addItem(item)
            }
        }
        if menu.items.isEmpty {
            placeholder(String(localized: "No Recently Closed Tabs"), symbol: "clock.arrow.circlepath", in: menu)
        }
    }

    private func refreshRecentHistory() {
        guard let historyMenu else { return }
        var items: [NSMenuItem] = []
        if let (actions, space) = browsingContext {
            let assignment = BrowserSpaceRuntimeAssignment(space: space)
            let icons = historyIcons(in: space, access: actions.spaceAccess)
            var seen = Set<String>()
            for entry in space.groupHistory {
                guard seen.insert(entry.url).inserted, let url = URL(string: entry.url), url.webScheme != nil else {
                    continue
                }
                let trimmed = entry.title.trimmingCharacters(in: .whitespacesAndNewlines)
                let item = NSMenuItem(
                    title: trimmed.isEmpty ? (url.host() ?? entry.url) : trimmed,
                    action: #selector(openHistoryItem(_:)), keyEquivalent: "")
                let host = OrbitPaletteCompletionHelper.normalizedHost(for: entry.url)
                setMenuIcon(host.flatMap { icons[$0] }, on: item)
                item.target = self
                item.representedObject = HistoryMenuEntry(url: url, assignment: assignment)
                items.append(item)
                if items.count >= 10 { break }
            }
        }
        replace(&recentHistoryItems, in: historyMenu, with: items)
    }

    private func historyIcons(
        in space: SpaceModel, access: BrowserSpaceAccessController
    ) -> [String: FaviconAssets.Image] {
        var icons: [String: FaviconAssets.Image] = [:]
        func include(_ id: UUID, url: String?) {
            guard let url, let icon = state.favicons.icon(of: id),
                let host = OrbitPaletteCompletionHelper.normalizedHost(for: url), icons[host] == nil
            else { return }
            icons[host] = icon
        }
        for member in space.groupMembers where !access.isLocked(member) {
            for tab in member.tabs.models { include(tab.id, url: tab.url) }
            for entry in member.archive.entries { include(entry.tab.id, url: entry.tab.url) }
        }
        return icons
    }

    /// A cached tab image may still need its menu-sized thumbnail decoded.
    private func setMenuIcon(_ favicon: FaviconAssets.Image?, on item: NSMenuItem) {
        item.image = NSImage(systemSymbolName: "globe", accessibilityDescription: nil)
        guard let favicon else { return }
        let size = CGSize(width: 16, height: 16)
        let cache = OrbitFaviconCache.shared
        func display(_ thumbnail: NSImage?) {
            guard let image = thumbnail?.copy() as? NSImage else { return }
            image.size = size
            item.image = image
        }
        let thumbnail = cache.image(for: favicon, targetPoints: size.width) {
            display(cache.image(for: favicon, targetPoints: size.width))
        }
        display(thumbnail)
    }

    // MARK: - Actions - Read model

    private func observeReadModel() {
        withObservationTracking {
            refreshBindings()
            refreshOffers()
        } onChange: { [weak self] in
            Task { @MainActor in self?.observeReadModel() }
        }
    }

    private func refreshBindings() {
        for (command, item, _) in commandItems {
            let shortcut = shortcuts.shortcut(for: command)
            let modifiers = shortcut?.modifiers.appKitModifierFlags ?? []
            let rawKey = shortcut.map { String($0.key.keyEquivalent.character) } ?? ""
            item.keyEquivalent = modifiers.contains(.shift) ? rawKey.uppercased() : rawKey
            item.keyEquivalentModifierMask = modifiers
        }
        // Keys a person gave to a command are that command's alone.
        let isTaken = shortcuts.commands(assignedTo: Self.selectionShortcut).contains(where: shortcuts.isCustomized)
        for item in selectionItems { item.keyEquivalent = isTaken ? "" : "e" }
        refreshAlternates()
    }

    /// Folds each Option alternate into the item before it when keys match plus Option.
    private func refreshAlternates() {
        for (command, item, _) in commandItems where command.isOptionAlternate {
            guard let menu = item.menu else { continue }
            let index = menu.index(of: item)
            guard index > 0 else { continue }
            let previous = menu.items[index - 1]
            let modifiers = previous.keyEquivalentModifierMask
            item.isAlternate =
                !item.keyEquivalent.isEmpty && item.keyEquivalent == previous.keyEquivalent
                && !modifiers.contains(.option) && item.keyEquivalentModifierMask == modifiers.union(.option)
        }
    }

    private func refreshPageRows() {
        guard let pageMenu else { return }
        var items = (shell.pageActions?.pageEngineRows ?? []).map { row in
            let item = NSMenuItem(title: row.title, action: #selector(chooseEngine(_:)), keyEquivalent: "")
            item.image = NSImage(systemSymbolName: row.symbol, accessibilityDescription: nil)
            item.state = row.isOn == true ? .on : .off
            item.target = self
            item.representedObject = row.choice
            return item
        }
        if shell.pageActions?.commandPage?.readerModeState.isActive == true {
            items.append(readerAppearanceItem)
        }
        replace(&pageItems, in: pageMenu, with: items)
    }

    private func refreshTitles(in menu: NSMenu) {
        for (command, item, title) in commandItems where item.menu === menu {
            item.title =
                shell.actions(for: command)?.displayMenuTitle(of: command).map { String(localized: $0) } ?? title
        }
    }

    private static func isAICommand(_ command: ShortcutCommand) -> Bool {
        command == .toggleAskPanel || command == .openAsk || command == .askAboutPage
    }

    private func refreshOffers() {
        let aiEnabled = OhmAIFeatures.shared.isEnabled
        for (command, item, _) in commandItems {
            item.isHidden =
                (!aiEnabled && Self.isAICommand(command)) || !command.isOffered(in: state)
                || BrowserMacCommand.of(command)?.isOfferedInMenuBar == false
        }
        deviceSimulatorItem?.isHidden = !aiEnabled
        for (action, item) in applicationItems where action == .commandLineAgents { item.isHidden = !aiEnabled }
        for menu in commandMenus {
            var lastShown: NSMenuItem?
            for item in menu.items {
                if item.isSeparatorItem { item.isHidden = lastShown?.isSeparatorItem ?? true }
                if !item.isHidden { lastShown = item }
            }
            if let lastShown, lastShown.isSeparatorItem { lastShown.isHidden = true }
        }
    }

    // MARK: - Actions - Items

    private func replace(_ current: inout [NSMenuItem], in menu: NSMenu, with items: [NSMenuItem]) {
        for item in current { menu.removeItem(item) }
        current = items.isEmpty ? [] : [.separator()] + items
        for item in current { menu.addItem(item) }
    }

    private func commands(_ groups: [[ShortcutCommand]], in menu: NSMenu) {
        for (index, group) in groups.enumerated() {
            if index > 0 { menu.addItem(.separator()) }
            for command in group { self.command(command, in: menu) }
        }
    }

    private func command(_ command: ShortcutCommand, titled title: String? = nil, in menu: NSMenu) {
        if !commandMenus.contains(where: { $0 === menu }) { commandMenus.append(menu) }
        let title = title ?? String(localized: command.menuTitle ?? command.title)
        let item = makeItem(title, #selector(runCommand(_:)), symbol: command.symbol)
        item.representedObject = command
        menu.addItem(item)
        commandItems.append((command, item, title))
    }

    private func applicationItem(_ action: BrowserMacApplicationAction, in menu: NSMenu) {
        let item = makeItem(
            action.title(in: shell), #selector(runApplicationAction(_:)),
            key: action.keyEquivalent, modifiers: action.modifiers, symbol: action.symbol)
        item.representedObject = action
        menu.addItem(item)
        applicationItems.append((action, item))
    }

    private func textItems(in edit: NSMenu) {
        let find = submenu(String(localized: "Find"), in: edit, symbol: "magnifyingglass")
        command(.findInPage, titled: String(localized: "Find…"), in: find)
        command(.findNext, in: find)
        command(.findPrevious, in: find)
        for action in [#selector(pressSelectionShortcut(_:)), #selector(useSelectionForFind(_:))] {
            let item = makeItem(
                String(localized: "Use Selection for Find"), action, key: "e", symbol: "text.magnifyingglass")
            item.tag = NSTextFinder.Action.setSearchString.rawValue
            find.addItem(item)
            selectionItems.append(item)
        }
        selectionItems[0].isHidden = true
        selectionItems[0].allowsKeyEquivalentWhenHidden = true
        standard(
            String(localized: "Jump to Selection"), #selector(NSResponder.centerSelectionInVisibleArea(_:)),
            key: "j", in: find, symbol: "scope")

        let spelling = submenu(String(localized: "Spelling and Grammar"), in: edit, symbol: "text.badge.checkmark")
        standard(
            String(localized: "Show Spelling and Grammar"), #selector(NSText.showGuessPanel(_:)), key: ":",
            in: spelling, symbol: "text.badge.checkmark")
        standard(
            String(localized: "Check Document Now"), #selector(NSText.checkSpelling(_:)), key: ";", in: spelling,
            symbol: "checkmark.circle")
        spelling.addItem(.separator())
        standard(
            String(localized: "Check Spelling While Typing"), #selector(NSTextView.toggleContinuousSpellChecking(_:)),
            in: spelling)
        standard(
            String(localized: "Check Grammar With Spelling"), #selector(NSTextView.toggleGrammarChecking(_:)),
            in: spelling)
        standard(
            String(localized: "Correct Spelling Automatically"),
            #selector(NSTextView.toggleAutomaticSpellingCorrection(_:)), in: spelling)

        let subs = submenu(String(localized: "Substitutions"), in: edit, symbol: "arrow.left.arrow.right")
        standard(
            String(localized: "Show Substitutions"), #selector(NSTextView.orderFrontSubstitutionsPanel(_:)), in: subs,
            symbol: "arrow.left.arrow.right")
        subs.addItem(.separator())
        standard(String(localized: "Smart Copy/Paste"), #selector(NSTextView.toggleSmartInsertDelete(_:)), in: subs)
        standard(
            String(localized: "Smart Quotes"), #selector(NSTextView.toggleAutomaticQuoteSubstitution(_:)), in: subs)
        standard(
            String(localized: "Smart Dashes"), #selector(NSTextView.toggleAutomaticDashSubstitution(_:)), in: subs)
        standard(
            String(localized: "Smart Links"), #selector(NSTextView.toggleAutomaticLinkDetection(_:)), in: subs)
        standard(
            String(localized: "Data Detectors"), #selector(NSTextView.toggleAutomaticDataDetection(_:)), in: subs)
        standard(
            String(localized: "Text Replacement"), #selector(NSTextView.toggleAutomaticTextReplacement(_:)), in: subs)

        let transforms = submenu(String(localized: "Transformations"), in: edit, symbol: "textformat")
        standard(String(localized: "Make Upper Case"), #selector(NSResponder.uppercaseWord(_:)), in: transforms)
        standard(String(localized: "Make Lower Case"), #selector(NSResponder.lowercaseWord(_:)), in: transforms)
        standard(String(localized: "Capitalize"), #selector(NSResponder.capitalizeWord(_:)), in: transforms)

        let speech = submenu(String(localized: "Speech"), in: edit, symbol: "waveform")
        standard(String(localized: "Start Speaking"), #selector(NSTextView.startSpeaking(_:)), in: speech)
        standard(String(localized: "Stop Speaking"), #selector(NSTextView.stopSpeaking(_:)), in: speech)
    }

    private func makeItem(
        _ title: String, _ action: Selector, key: String = "",
        modifiers: NSEvent.ModifierFlags = .command, symbol: String?
    ) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.keyEquivalentModifierMask = modifiers
        item.target = self
        setSymbol(symbol, of: item)
        return item
    }

    private func setSymbol(_ symbol: String?, of item: NSMenuItem) { pendingSymbols[ObjectIdentifier(item)] = symbol }

    private func loadSymbols(in menu: NSMenu) {
        guard !pendingSymbols.isEmpty else { return }
        for item in menu.items {
            guard let symbol = pendingSymbols.removeValue(forKey: ObjectIdentifier(item)) else { continue }
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        }
    }

    private func placeholder(_ title: String, symbol: String, in menu: NSMenu) {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        item.isEnabled = false
        menu.addItem(item)
    }

    private func submenu(_ title: String, in parent: NSMenu, symbol: String? = nil) -> NSMenu {
        let menu = NSMenu(title: title)
        menu.delegate = self
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.submenu = menu
        setSymbol(symbol, of: item)
        parent.addItem(item)
        return menu
    }

    private func standard(
        _ title: String, _ action: Selector, key: String = "", modifiers: NSEvent.ModifierFlags = .command,
        in menu: NSMenu, target: AnyObject? = nil, symbol: String? = nil
    ) {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = target
        item.keyEquivalentModifierMask = modifiers
        if let symbol, item.image == nil { setSymbol(symbol, of: item) }
        menu.addItem(item)
    }
}
