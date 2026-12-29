import AppKit

extension BrowserMacShell {
    // MARK: - Variables

    /// The menu bar's commands as they run in the key browser window.
    var activeActions: BrowserCommandActions? {
        windows?.activeActions
    }

    /// The commands as they run on the page in front: a key Quick Window's
    /// own page, or else the key browser window's.
    var pageActions: BrowserCommandActions? {
        windows?.activeQuickWindowActions ?? activeActions
    }

    /// Whether the application can check for updates, which an isolated
    /// launch without an update feed cannot.
    var canCheckForUpdates: Bool {
        application?.softwareUpdates.isEnabled == true
    }

    // MARK: - Actions - Shortcuts

    /// Runs the Ohm command `event`'s chord is bound to, or an engine
    /// binding no Ohm command claims, such as an extension's, and answers
    /// whether it was taken. The shell is offered every key down before any
    /// view sees it, when an engine is about to hand one to a page, and when
    /// the menu bar's items let one go; `stage` says which.
    ///
    /// Before a page, the command's preference decides, as in other browsers:
    /// Prefer Ohm runs it now; Use Both runs it on a quick second press of
    /// keys the page kept; otherwise the page's engine hands a key the page
    /// lets go to the menu bar, which runs the command then. Ohm's own
    /// views, such as the location field or the sidebar, get every Ohm
    /// shortcut before they see the key. Text editing keys bound to a command
    /// always reach the focused page or field first, and the menu bar runs the
    /// command when the field has nothing to do with them.
    func handleShortcut(_ event: NSEvent, at stage: BrowserMacKeyStage) -> Bool {
        guard let windows, let application, event.type == .keyDown,
            NSApp.modalWindow == nil, NSApp.keyWindow?.attachedSheet == nil,
            let shortcut = BrowserShortcut(event: event), shortcut.isValid
        else { return false }
        if shortcut == BrowserShortcut(key: .character("q"), modifiers: .command) {
            confirmPersonsQuit()
            return true
        }
        guard application.browser.core.state.setupCompleted != false else { return false }
        guard !isQuitting else { return true }
        if let flyout = openFlyout(for: shortcut, in: NSApp.keyWindow ?? event.window) {
            if stage.viewSeesFirst { _ = (NSApp.keyWindow ?? flyout).performKeyEquivalent(with: event) }
            return true
        }
        // A focused Chromium page keeps the window-cycling key from AppKit,
        // so it cycles here for every page.
        if BrowserMacWindowCycling.cycle(for: event) { return true }
        // The application menu runs Settings once a page lets the key go.
        if !stage.pageSeesFirst, shortcut == BrowserShortcut(key: .character(","), modifiers: .command) {
            BrowserMacApplicationAction.settings.perform(in: self)
            return true
        }
        // Inspector, extension popup and system dialog responders are not a
        // browser workspace. Their editing and close shortcuts stay local.
        let context = windows.activeContext
        guard context != nil || windows.isQuickWindowKey else { return false }
        if let command = application.shortcuts.command(for: event, isEnabled: canPerform) {
            if stage.viewSeesFirst, application.shortcuts.yieldsToTextEditing(command) { return false }
            let isToggleCommand = Self.isToggleCommand(command)
            if isToggleCommand,
                (NSApp.keyWindow?.firstResponder as? NSTextInputClient)?.hasMarkedText() == true
            {
                return false
            }
            if stage.pageSeesFirst, !runsBeforePage(command, pressed: event, shortcut: shortcut) { return false }
            if isToggleCommand, event.isARepeat { return true }
            perform(command)
            return true
        }
        // What no Ohm command claims can belong to the engine, such as an
        // extension's binding in the Space of the page in front: a key Quick
        // Window's page, a Peek, or the active tab. It goes ahead of the page,
        // as an extension's shortcut expects.
        guard let page = pageActions?.commandPage else { return false }
        return application.browser.core.engines.macExtensions?.performShortcut(for: event, page: page) == true
    }

    /// The flyout owns the whole ⌘1–9 range, even when it has fewer rows. SwiftUI can leave the
    /// presenting window key or move focus into the popover itself.
    private func openFlyout(for shortcut: BrowserShortcut, in window: NSWindow?) -> NSWindow? {
        guard shortcut.modifiers == .command, case .character("1"..."9") = shortcut.key, let window else { return nil }
        if window.accessibilityRole() == .popover { return window }
        return window.childWindows?.last { $0.isVisible && $0.accessibilityRole() == .popover }
    }

    /// Whether `command` runs before the focused page sees `event`, a press of
    /// `shortcut`: its preference is Prefer Ohm, or it is Use Both and this
    /// presses again keys the page kept. Any other Use Both press is one the
    /// page sees first, unless an input method is composing text there.
    private func runsBeforePage(_ command: ShortcutCommand, pressed event: NSEvent, shortcut: BrowserShortcut) -> Bool {
        guard let preference = application?.shortcuts.preference(for: command) else { return false }
        if preference.runsBeforePage { return true }
        guard preference.takesSecondPress,
            (NSApp.keyWindow?.firstResponder as? NSTextInputClient)?.hasMarkedText() != true
        else { return false }
        if pageKeptShortcut.isSecondPress(event, of: command, shortcut: shortcut) { return true }
        pageKeptShortcut.pageSees(event, of: command, shortcut: shortcut)
        return false
    }

    /// Takes `event` at the menu bar before any item matches it, and answers
    /// whether it was taken. A press a page let go is no longer one it kept,
    /// and one whose second press already ran its command is dropped. Text
    /// editing keys bound to a command go to the Edit menu's item while the
    /// focused page or field takes text and the item can act, and to the
    /// command otherwise, wherever its menu sits.
    func menuBarReceives(_ event: NSEvent, editMenu: NSMenu?) -> Bool {
        if pageKeptShortcut.pageLetGo(event) { return true }
        guard let application, event.type == .keyDown, let shortcut = BrowserShortcut(event: event) else {
            return false
        }
        if openFlyout(for: shortcut, in: NSApp.keyWindow ?? event.window) != nil { return true }
        guard let command = application.shortcuts.command(for: shortcut, isEnabled: canPerform),
            application.shortcuts.yieldsToTextEditing(command)
        else { return false }
        if (NSApp.keyWindow?.firstResponder as? NSView)?.inputContext != nil, let editMenu,
            let item = editMenu.items.first(where: { BrowserShortcut(keyEquivalentOf: $0) == shortcut })
        {
            editMenu.update()
            if item.isEnabled, let action = item.action, NSApp.sendAction(action, to: item.target, from: item) {
                return true
            }
        }
        perform(command)
        return true
    }

    // MARK: - Actions - Commands

    /// Whether `command` can run now: never while a quit is prepared or a
    /// modal window or sheet is up, and otherwise as the key window's own
    /// commands say. A new window needs no window, and any other window that
    /// has a close button, such as Settings, can close itself.
    func canPerform(_ command: ShortcutCommand) -> Bool {
        guard application?.browser.core.state.setupCompleted != false, !isQuitting,
            NSApp.modalWindow == nil, NSApp.keyWindow?.attachedSheet == nil
        else { return false }
        if let windowless = BrowserMacCommand.of(command)?.withoutWindow, let windows {
            return actions(for: command) != nil || windowless.isAvailable(windows)
        }
        return actions(for: command)?.canPerform(command) == true
    }

    /// Runs `command` in the key browser window, or on the page of a key
    /// Quick Window, or with neither, the commands that need no window.
    func perform(_ command: ShortcutCommand) {
        if Self.isToggleCommand(command) {
            if NSApp.currentEvent?.type == .keyDown && NSApp.currentEvent?.isARepeat == true { return }
            if (NSApp.keyWindow?.firstResponder as? NSTextInputClient)?.hasMarkedText() == true { return }
        }
        guard canPerform(command) else { return }
        // Only the window knows what it showed before its Agents tab.
        if command == .openAsk, let window = activeActions?.browser.windowID {
            NotificationCenter.default.post(name: .orbitToggleAgents, object: window)
            return
        }
        if let actions = actions(for: command) {
            actions.perform(command)
            return
        }
        if let windows { BrowserMacCommand.of(command)?.withoutWindow?.run(windows) }
    }

    private static func isToggleCommand(_ command: ShortcutCommand) -> Bool {
        [.toggleCommandBar, .toggleAskPanel, .openAsk, .toggleReaderFocus].contains(command)
    }

    /// The actions `command` runs with now: the page in front's for a command
    /// on a page, or else the key browser window's.
    func actions(for command: ShortcutCommand) -> BrowserCommandActions? {
        BrowserMacCommand.of(command)?.actsOnPage == true ? pageActions : activeActions
    }

    // MARK: - Actions - Engine window requests

    /// Focuses the key window's location field.
    func focusLocation() {
        activeActions?.openLocation()
    }

    /// Ohm keeps a page by pinning its tab.
    func bookmarkActivePage() {
        activeActions?.toggleSelectedTabPinned()
    }

    /// Shows the key window's launcher, which searches its tabs.
    func showTabSearch() {
        windows?.activeContext?.chrome.presentCommandPalette()
    }

    // MARK: - Actions - Application

    /// The standard About panel, crediting the engine that owns the process.
    func showAbout() {
        var options: [NSApplication.AboutPanelOptionKey: Any] = [
            .applicationName: ProductIdentity.name,
            .applicationVersion: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
                ?? "",
            .applicationIcon: NSApp.applicationIconImage as Any,
        ]
        if let credits = engineHost.aboutCredits { options[.credits] = NSAttributedString(string: credits) }
        NSApp.orderFrontStandardAboutPanel(options: options)
    }

    func checkForUpdates() {
        application?.softwareUpdates.checkForUpdates()
    }

    /// Opens Settings in the browser window the person is using, opening one
    /// only when none is open.
    func openSettings() {
        guard let context = windows?.contextBringingBrowserWindowForward() else { return }
        application?.openSettings(in: context.windowID)
    }

    /// Reports a problem with what the browser window the person is using shows, opening one only when none is open.
    func reportProblem() {
        guard let windows, let application, let context = windows.contextBringingBrowserWindowForward() else { return }
        BrowserCommandActions(
            browser: context.browser, pages: context.pages, chrome: context.chrome, windows: windows,
            spaceAccess: application.spaceAccess, targetWindowID: context.windowID
        ).reportProblem()
    }

    /// Opens the passwords of the Space the person is using.
    func openPasswords() {
        application?.openPasswords()
    }
}
