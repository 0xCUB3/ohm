import SwiftUI
import UIKit

struct MobileBrowserCommands: Commands {
    // MARK: - Variables

    let shortcuts: BrowserShortcutStore
    @FocusedValue(\.mobileBrowserCommandContext) private var context

    // MARK: - Body

    var body: some Commands {
        CommandGroup(replacing: .appSettings) {
            Button("Settings…", systemImage: "gearshape") { context?.model.openSettings() }
                .keyboardShortcut(",", modifiers: .command)
                .disabled(context == nil)
        }

        CommandGroup(after: .newItem) { menu(.file, excluding: .printPage) }
        CommandMenu(ShortcutMenu.navigate.title) { menu(.navigate) }
        CommandMenu(ShortcutMenu.tabs.title) { menu(.tabs, selects: .tab) }
        CommandMenu(ShortcutMenu.spaces.title) { menu(.spaces, selects: .space) }
        CommandMenu(ShortcutMenu.page.title) { menu(.page) }
        CommandGroup(replacing: .printItem) {
            MobileBrowserCommandButton(command: .printPage, shortcuts: shortcuts, context: context)
        }
        CommandGroup(after: .sidebar) {
            menu(.view)
            if UIDevice.current.userInterfaceIdiom == .pad {
                Divider()
                Button("Customize Toolbar…", systemImage: "slider.horizontal.3") {
                    context?.model.send(.present(.customizeToolbar))
                }
                .disabled(context == nil)
            }
        }
    }

    // MARK: - Actions - Menus

    private func menu(
        _ menu: ShortcutMenu, excluding excluded: ShortcutCommand? = nil, selects target: NumberedSelectionTarget? = nil
    ) -> some View {
        MobileBrowserCommandMenu(
            menu: menu, excluded: excluded, target: target, shortcuts: shortcuts, context: context)
    }
}

/// One of the core's menus, with the commands iPad supports and offers now.
private struct MobileBrowserCommandMenu: View {
    // MARK: - Variables

    let menu: ShortcutMenu
    let excluded: ShortcutCommand?
    /// What the menu's numbered commands choose, in a menu that has them.
    let target: NumberedSelectionTarget?
    let shortcuts: BrowserShortcutStore
    let context: MobileBrowserCommandContext?

    /// The menu's groups, without empty ones, so no orphan divider appears.
    private var groups: [[ShortcutCommand]] {
        menu.groups.compactMap { group in
            let commands = group.filter { command in
                guard command != excluded, command.selects == nil else { return false }
                if command == .newWindow { return true }
                guard let action = MobileBrowserCommand.all[command] else { return false }
                return context.map(action.isAvailable) ?? true
            }
            return commands.isEmpty ? nil : commands
        }
    }

    // MARK: - Body

    var body: some View {
        let groups = groups
        ForEach(groups.indices, id: \.self) { index in
            if index > 0 { Divider() }
            ForEach(groups[index], id: \.self) {
                MobileBrowserCommandButton(command: $0, shortcuts: shortcuts, context: context)
            }
        }
        if let target {
            Divider()
            numberedButtons(for: target)
        }
    }

    // MARK: - Actions - Subviews

    private func numberedButtons(for target: NumberedSelectionTarget) -> some View {
        let selections = context.map { $0.browser.core.numberedSelections(windowID: $0.browser.windowID) } ?? [:]
        return ForEach(1...9, id: \.self) { number in
            let command = ShortcutCommand.selecting(target, number: number)
            let selection = command.flatMap { selections[$0] }
            Button(
                target == .tab ? "Select Tab \(number)" : "Select Space \(number)", systemImage: "\(number).square"
            ) {
                if let selection { context?.select(selection, as: target) }
            }
            .keyboardShortcut(command.flatMap(shortcuts.keyboardShortcut))
            .disabled(selection == nil)
        }
    }
}

/// The menu's item for a command: its title and symbol, the platform's action
/// and the person's chord, enabled while the window can run it.
private struct MobileBrowserCommandButton: View {
    // MARK: - Types

    private struct Alias {
        let command: ShortcutCommand
        let title: LocalizedStringResource
        let shortcut: KeyboardShortcut
    }

    // MARK: - Static Variables

    /// Second chords for commands the table already carries; the store holds
    /// exactly one binding per command, so these stay literal to preserve
    /// ⌘←/→ and ⇧⌘[/] on iPad hardware keyboards when a person rebinds them.
    private static let aliases: [ShortcutCommand: [Alias]] = [
        .back: [.init(command: .back, title: "Back (Arrow)", shortcut: .init(.leftArrow))],
        .forward: [.init(command: .forward, title: "Forward (Arrow)", shortcut: .init(.rightArrow))],
        .nextTab: [
            .init(
                command: .previousTab, title: "Previous Tab (Bracket)",
                shortcut: .init("[", modifiers: [.command, .shift])),
            .init(command: .nextTab, title: "Next Tab (Bracket)", shortcut: .init("]", modifiers: [.command, .shift])),
        ],
    ]

    // MARK: - Variables

    let command: ShortcutCommand
    let shortcuts: BrowserShortcutStore
    let context: MobileBrowserCommandContext?

    @Environment(\.openWindow) private var openWindow

    // MARK: - Body

    var body: some View {
        if command == .newWindow {
            Button("New Window", systemImage: command.symbol) { openWindow(value: MobileWindowRequest()) }
                .keyboardShortcut(shortcuts.keyboardShortcut(for: command))
        } else if let action = MobileBrowserCommand.all[command] {
            button(
                command, title: action.menuTitle(context) ?? command.menuTitle ?? command.title,
                shortcut: shortcuts.keyboardShortcut(for: command))
            ForEach(Self.aliases[command] ?? [], id: \.shortcut) {
                button($0.command, title: $0.title, shortcut: $0.shortcut)
            }
        }
    }

    // MARK: - Actions - Subviews

    private func button(
        _ command: ShortcutCommand, title: LocalizedStringResource, shortcut: KeyboardShortcut?
    ) -> some View {
        let action = MobileBrowserCommand.all[command]
        let isEnabled = context.flatMap { action?.isEnabled($0) } == true
        return Button(title, systemImage: command.symbol) {
            if let context { action?.run(context) }
        }
        .keyboardShortcut(shortcut)
        .disabled(!isEnabled)
    }
}
