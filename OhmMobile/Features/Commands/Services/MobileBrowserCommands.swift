import SwiftUI

struct MobileBrowserCommands: Commands {
    // MARK: - Types

    private struct ShortcutAlias {
        let command: ShortcutCommand
        let title: LocalizedStringResource
        let key: KeyEquivalent
        let modifiers: EventModifiers
    }

    // MARK: - Static Variables

    private static let fileCustomCommands: Set<ShortcutCommand> = [
        .newWindow, .newTab, .newPrivateWindow,
    ]
    private static let navigateCustomCommands: Set<ShortcutCommand> = [.openLocation]
    /// Second chords for commands the table already carries; the store holds
    /// exactly one binding per command, so these stay literal to preserve
    /// ⌘←/→ and ⇧⌘[/] on iPad hardware keyboards when a person rebinds them.
    private static let shortcutAliases: [ShortcutCommand: [ShortcutAlias]] = [
        .back: [.init(command: .back, title: "Back (Arrow)", key: .leftArrow, modifiers: .command)],
        .forward: [.init(command: .forward, title: "Forward (Arrow)", key: .rightArrow, modifiers: .command)],
        .nextTab: [
            .init(
                command: .previousTab, title: "Previous Tab (Bracket)", key: "[", modifiers: [.command, .shift]),
            .init(command: .nextTab, title: "Next Tab (Bracket)", key: "]", modifiers: [.command, .shift]),
        ],
    ]

    // MARK: - Variables

    let shortcuts: BrowserShortcutStore
    @Environment(\.openWindow) private var openWindow
    @FocusedValue(\.mobileBrowserCommandContext) private var context

    // MARK: - Body

    var body: some Commands {
        CommandGroup(replacing: .appSettings) {
            Button("Settings…", systemImage: "gearshape") {
                context?.openSettings(.general)
            }
            .keyboardShortcut(",", modifiers: .command)
            .disabled(context == nil)
        }

        CommandGroup(after: .newItem) {
            menuGroups(.file, excluding: [.printPage], custom: Self.fileCustomCommands)
        }

        CommandMenu(ShortcutMenu.navigate.title) {
            menuGroups(.navigate, custom: Self.navigateCustomCommands)
        }

        CommandMenu(ShortcutMenu.tabs.title) {
            menuGroups(.tabs)
            Divider()
            numberedSelectionButtons(for: .tab)
        }

        CommandMenu(ShortcutMenu.spaces.title) {
            menuGroups(.spaces)
            Divider()
            numberedSelectionButtons(for: .space)
        }

        CommandMenu(ShortcutMenu.page.title) {
            menuGroups(.page)
        }

        CommandGroup(replacing: .printItem) {
            button(.printPage)
        }

        CommandGroup(after: .sidebar) {
            menuGroups(.view)
        }
    }

    // MARK: - Actions - Menu Layout

    /// Groups from `menu` filtered to commands iPad supports and offers now,
    /// skipping empty groups so no orphan divider appears.
    private func visibleGroups(
        in menu: ShortcutMenu,
        excluding excluded: Set<ShortcutCommand> = [],
        custom: Set<ShortcutCommand> = []
    ) -> [[ShortcutCommand]] {
        menu.groups.compactMap { group in
            let commands = group.filter { command in
                guard !excluded.contains(command), command.selects == nil else { return false }
                if custom.contains(command) { return true }
                guard let action = MobileBrowserCommand.of(command) else { return false }
                return context.map(action.isAvailable) ?? true
            }
            return commands.isEmpty ? nil : commands
        }
    }

    @ViewBuilder
    private func menuGroups(
        _ menu: ShortcutMenu,
        excluding excluded: Set<ShortcutCommand> = [],
        custom: Set<ShortcutCommand> = []
    ) -> some View {
        let groups = visibleGroups(in: menu, excluding: excluded, custom: custom)
        ForEach(groups.indices, id: \.self) { index in
            if index > 0 { Divider() }
            ForEach(groups[index], id: \.self) { command in
                menuItem(for: command)
            }
        }
    }

    @ViewBuilder
    private func menuItem(for command: ShortcutCommand) -> some View {
        switch command {
        case .newWindow:
            Button("New Window", systemImage: command.symbol) {
                openWindow(value: MobileWindowRequest())
            }
            .keyboardShortcut(shortcut(.newWindow))
        case .newTab:
            Button("New Tab", systemImage: command.symbol) {
                context?.openNewTab()
            }
            .keyboardShortcut(shortcut(.newTab))
            .disabled(context == nil)
        case .newPrivateWindow:
            Button(
                context?.isPrivateBrowsing == true
                    ? "Leave Private Browsing" : "Private Browsing",
                systemImage: command.symbol
            ) {
                context?.togglePrivateBrowsing()
            }
            .keyboardShortcut(shortcut(.newPrivateWindow))
            .disabled(context == nil)
        case .openLocation:
            Button("Open Location", systemImage: command.symbol) {
                context?.openLocation()
            }
            .keyboardShortcut(shortcut(.openLocation))
            .disabled(context == nil)
        default:
            button(command)
            if let aliases = Self.shortcutAliases[command] {
                ForEach(aliases.indices, id: \.self) { index in
                    let item = aliases[index]
                    alias(item.command, item.title, item.key, modifiers: item.modifiers)
                }
            }
        }
    }

    private func numberedSelectionButtons(for target: NumberedSelectionTarget) -> some View {
        let selections = numberedSelections
        return ForEach(1...9, id: \.self) { number in
            let command = ShortcutCommand.selecting(target, number: number)
            Button(
                target == .tab ? "Select Tab \(number)" : "Select Space \(number)",
                systemImage: "\(number).square"
            ) {
                if let selection = command.flatMap({ numberedSelections[$0] }) {
                    if target == .tab {
                        if let tabID = selection.tabID { context?.selectTab(tabID) }
                    } else {
                        context?.selectSpace(selection.spaceID)
                    }
                }
            }
            .keyboardShortcut(command.flatMap(shortcut))
            .disabled(command.flatMap { selections[$0] } == nil)
        }
    }

    /// The menu's item for `command`: its title and symbol, the window's
    /// action from the platform's command table and the person's chord,
    /// enabled while the window can run it.
    @ViewBuilder
    private func button(_ command: ShortcutCommand) -> some View {
        if let action = MobileBrowserCommand.of(command), context.map(action.isAvailable) ?? true {
            Button(
                action.menuTitle(context) ?? command.menuTitle ?? command.title,
                systemImage: command.symbol
            ) {
                if let context { action.run(context) }
            }
            .keyboardShortcut(shortcut(command))
            .disabled(context.map(action.isEnabled) != true)
        }
    }

    /// A second chord for `command`, which runs and enables as the command's
    /// own item does.
    @ViewBuilder
    private func alias(
        _ command: ShortcutCommand, _ title: LocalizedStringResource, _ key: KeyEquivalent,
        modifiers: EventModifiers
    ) -> some View {
        if let action = MobileBrowserCommand.of(command) {
            Button(title, systemImage: command.symbol) {
                if let context { action.run(context) }
            }
            .keyboardShortcut(key, modifiers: modifiers)
            .disabled(context.map(action.isEnabled) != true)
        }
    }

    private func shortcut(
        _ command: ShortcutCommand
    ) -> KeyboardShortcut? {
        shortcuts.keyboardShortcut(for: command)
    }

    /// Where each numbered selection command leads right now, per the core.
    private var numberedSelections: [ShortcutCommand: NumberedSelection] {
        context?.numberedSelections ?? [:]
    }
}
