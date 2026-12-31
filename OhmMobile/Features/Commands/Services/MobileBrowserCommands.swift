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
        CommandMenu(ShortcutMenu.page.title) {
            menu(.page)
            if let context, !context.showsPeek, let item = context.model.websiteModeItem {
                OrbitTabMenuItems([item])
            }
        }
        CommandGroup(replacing: .printItem) {
            MobileBrowserCommandButton(command: .printPage, shortcuts: shortcuts, context: context)
        }
        CommandGroup(after: .sidebar) {
            menu(.view)
            if UIDevice.current.userInterfaceIdiom == .pad {
                Divider()
                viewScreenMenu
                Button("Customize Toolbar…", systemImage: "slider.horizontal.3") {
                    context?.model.send(.present(.customizeToolbar))
                }
                .disabled(context == nil)
            }
        }
    }

    // MARK: - Actions - Menus

    private var screenModel: MobileBrowserRootModel? {
        guard let context, !context.isPrivate, !context.model.selectedSpaceIsLocked,
            context.model.presentation.sheet == nil
        else { return nil }
        return context.model
    }

    @ViewBuilder private var viewScreenMenu: some View {
        if let model = screenModel {
            Menu("View Screen", systemImage: "display") {
                if model.pairedMacs.isEmpty {
                    Label("No Linked Macs", systemImage: "desktopcomputer").labelStyle(.titleAndIcon)
                }
                ForEach(model.pairedMacs) { mac in
                    Button(mac.name, systemImage: mac.symbol) {
                        guard let current = screenModel, current === model,
                            let linked = current.pairedMacs.first(where: { $0.id == mac.id && $0.isReachable })
                        else { return }
                        current.askStore?.takeover.viewScreen(
                            of: linked.id, named: linked.name, in: current.browser.windowID)
                    }
                    .disabled(!mac.isReachable)
                }
                .labelStyle(.titleAndIcon)
            }
            .labelStyle(.titleAndIcon)
        }
    }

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
                if command == .closeWindow { return UIDevice.current.userInterfaceIdiom == .pad }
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
    // MARK: - Variables

    let command: ShortcutCommand
    let shortcuts: BrowserShortcutStore
    let context: MobileBrowserCommandContext?

    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissWindow) private var dismissWindow

    // MARK: - Body

    var body: some View {
        if command == .newWindow {
            Button("New Window", systemImage: command.symbol) { openWindow(value: MobileWindowRequest()) }
                .keyboardShortcut(shortcuts.keyboardShortcut(for: command))
        } else if command == .closeWindow {
            Button("Close Window", systemImage: command.symbol) { dismissWindow() }
                .keyboardShortcut(
                    shortcuts.keyboardShortcut(for: command)
                        ?? (shortcuts.isCustomized(command)
                            ? nil : KeyboardShortcut("w", modifiers: [.command, .shift]))
                )
                .disabled(context == nil)
        } else if let action = MobileBrowserCommand.all[command] {
            let isEnabled = context.flatMap { action.isEnabled($0) } == true
            Button(action.menuTitle(context) ?? command.menuTitle ?? command.title, systemImage: command.symbol) {
                if let context { action.run(context) }
            }
            .keyboardShortcut(
                shortcuts.keyboardShortcut(for: command)
                    ?? (shortcuts.isCustomized(command) ? nil : action.defaultShortcut)
            )
            .disabled(!isEnabled)
        }
    }
}

/// Registers secondary hardware-keyboard chords (`⌘←/→`, `⇧⌘[/]`, `⇧⌘\`) outside the visible menu bar. Back and
/// Forward go to an open Peek's page, as the menus' do; the others wait for it to close, and all wait under a sheet.
struct MobileBrowserShortcutAliases: View {
    // MARK: - Variables

    let model: MobileBrowserRootModel
    let isComposing: Bool

    @FocusedValue(\.mobileBrowserCommandContext) private var context

    /// Whether a sheet lies over the window.
    private var isCovered: Bool { model.presentation.sheet != nil }
    private var page: MobileBrowserPage? {
        isCovered || model.selectedSpaceIsLocked ? nil : context?.page
    }
    private var canLeaveTab: Bool { !isCovered && !model.selectedSpaceIsLocked && context?.showsPeek == false }

    // MARK: - Body

    var body: some View {
        ZStack {
            if !isComposing {
                let page = page
                let canLeaveTab = canLeaveTab
                let canChangeTab = canLeaveTab && model.neighboringTabs.count > 1
                Button("Back") { perform { context?.stepBack() } }
                    .keyboardShortcut(.leftArrow)
                    .disabled(
                        isCovered || model.selectedSpaceIsLocked || model.presentation.isKeyboardShown
                            || context?.canStepBack != true
                    )
                Button("Forward") { perform { page?.goForward() } }
                    .keyboardShortcut(.rightArrow)
                    .disabled(page?.live.canGoForward != true)
                Button("Previous Tab") { perform { _ = model.showNeighbor(-1) } }
                    .keyboardShortcut("[", modifiers: [.command, .shift])
                    .disabled(!canChangeTab)
                Button("Next Tab") { perform { _ = model.showNeighbor(1) } }
                    .keyboardShortcut("]", modifiers: [.command, .shift])
                    .disabled(!canChangeTab)
                Button("Tab Overview") {
                    perform {
                        if model.overview.phase.isOpenOrOpening {
                            model.overview.close()
                        } else {
                            model.overview.open()
                        }
                    }
                }
                .keyboardShortcut("\\", modifiers: [.command, .shift])
                .disabled(!canLeaveTab)
            }
        }
        .frame(width: 0, height: 0)
        .opacity(0)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    // MARK: - Actions - Commands

    /// Runs `action` unless a view inside the window presented something over it that the model doesn't know of, such
    /// as the Space sheet or an alert. A popover covers nothing.
    private func perform(_ action: () -> Void) {
        if let root = model.pages.presentationWindow?.rootViewController,
            sequence(first: root, next: \.presentedViewController).dropFirst().contains(where: {
                !$0.isBeingDismissed && $0.modalPresentationStyle != .popover
            })
        {
            return
        }
        action()
    }
}
