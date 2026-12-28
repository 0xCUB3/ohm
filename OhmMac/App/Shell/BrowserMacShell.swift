import AppKit
import OhmCore
import OhmPageProbe
import UserNotifications

/// Ohm's Mac application shell, which either engine's product runs: the
/// launch, or recovery when the session cannot open; the windows the core
/// restores; the menu bar; reopen and the Dock menu; links and documents from
/// other apps and system sign-in; the engine's own windows; and quit. The
/// engine that owns the process asks it through its entry points and answers
/// the little only it can through its `BrowserMacEngineHost`.
@MainActor
final class BrowserMacShell {
    // MARK: - Types

    /// What runs once the launch built the application.
    private struct Running {
        let application: BrowserMacApplication
        let windows: BrowserMacWindows
        let quit: BrowserMacQuit
        let menuBar: BrowserMacMenuBar
        let dockMenu: BrowserMacDockMenu
        let externalOpening: BrowserMacExternalOpening
        /// Lets the `ohm` command, and the agents that run it, reach this app.
        let commandLine: OhmMacExternalAgentHost
    }

    private struct PendingOpen {
        let urls: [URL]
        let handoff: PageReference?
        let isHandoff: Bool
    }

    private struct PendingSignIn {
        let url: URL
        let windowID: UUID
        let declined: @MainActor () -> Void
    }

    // MARK: - Variables

    let engineHost: any BrowserMacEngineHost
    private var launch: BrowserApplicationLaunch<BrowserMacApplication>?
    private var recovery: BrowserMacLaunchRecovery?
    private var running: Running?
    private var pendingOpens: [PendingOpen] = []
    private var pendingSignIns: [PendingSignIn] = []
    private var pendingCredentialExchangeTokens: [UUID] = []
    private var keyMonitor: Any?
    private var askNotifier: OhmAskNotifier?
    private let mouseButtons = BrowserMacMouseButtons()
    let pageKeptShortcut = BrowserMacPageKeptShortcut()

    /// The application, once the launch built it.
    var application: BrowserMacApplication? { running?.application }
    var pairedMacs: [BrowserLinkedDevice] { application?.ohm.intelligence?.deviceLink.pairedMacs ?? [] }
    /// The windows, once the launch built the application.
    var windows: BrowserMacWindows? { running?.windows }
    /// What lets command line agents in, once the launch built the application.
    var commandLine: OhmMacExternalAgentHost? { running?.commandLine }
    /// Whether a quit is being prepared or finished, so nothing new opens.
    var isQuitting: Bool { running?.quit.isQuitting ?? false }

    // MARK: - Initializers

    init(engineHost: any BrowserMacEngineHost) {
        self.engineHost = engineHost
        UNUserNotificationCenter.current().delegate = BrowserHostedWebNotificationSystemResponder.shared
    }

    // MARK: - Actions - Launch

    /// Builds the application with `factory` and opens what the core says the
    /// launch opens, or shows recovery when the session cannot open and
    /// continues from there once it can. A retry runs `factory` again.
    func start(launching factory: @escaping @MainActor () throws -> BrowserMacApplication) {
        guard launch == nil else { return }
        // Info.plist has the system's allocator pack Ohm's memory tightly, a
        // sixth less of it. That isn't for the programs its agents run.
        unsetenv("MallocSpaceEfficient")
        let launch = BrowserApplicationLaunch(factory)
        self.launch = launch
        if let application = launch.value {
            run(application)
        } else {
            recovery = BrowserMacLaunchRecovery(launch: launch) { [weak self] in self?.run($0) }
        }
    }

    /// Runs the application the launch built. A test host builds it and
    /// shows nothing: no window, menu, Dock tile or sync of its own.
    private func run(_ application: BrowserMacApplication) {
        guard running == nil else { return }
        let windows = BrowserMacWindows(application: application, engineHost: engineHost)
        let menuBar = BrowserMacMenuBar(
            shell: self, shortcuts: application.shortcuts, state: application.browser.core.state)
        running = Running(
            application: application, windows: windows,
            quit: BrowserMacQuit(application: application, windows: windows), menuBar: menuBar,
            dockMenu: BrowserMacDockMenu(application: application, windows: windows),
            externalOpening: BrowserMacExternalOpening(application: application, windows: windows),
            commandLine: OhmMacExternalAgentHost(application: application))
        recovery?.close()
        recovery = nil
        guard application.presentsInstalledApplicationUI else { return }
        BrowserMacAppearance.shared.start()
        BrowserMacDockTile.shared.start(following: application.browser.core)
        let background = application.launchesInBackground
        windows.openLaunchWindows(activation: background ? .background : .key)
        askNotifier = OhmAskNotifier(application: application, windows: windows) { [weak windows] in
            guard let windows else { return nil }
            let request = BrowserMacWindowRequest.normal(sourceWindowID: nil)
            windows.open(request, activation: .key)
            return windows.isBrowserWindowOpen(request.id) ? request.id : nil
        }
        menuBar.install()
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if OrbitShellKeyMonitor.claims(event) { return event }
            let window = NSApp.keyWindow
            if (window?.firstResponder as? TakeoverNSView)?.sendsKeysToRemote == true { return event }
            let stage: BrowserMacKeyStage =
                BrowserWebHostView.isPageContent(window?.firstResponder) ? .beforePage : .beforeOhmView
            let handled = self?.handleShortcut(event, at: stage) == true
            // A key the page takes may edit it, so its own Undo comes first
            // again; see `BrowserMacWindowUndo`.
            if !handled, stage == .beforePage, let browserWindow = window as? BrowserMacWindow,
                !BrowserMacWindowUndo.isUndoOrRedo(event)
            {
                browserWindow.undoLeadsPage = false
            }
            return handled ? nil : event
        }
        mouseButtons.start()
        if OhmAIFeatures.shared.isEnabled {
            running?.commandLine.start()
        }
        application.ohm.resumeHostingIfChosen()
        application.filterLists.start()
        // Sync waits past the first frame except during onboarding, where CloudKit should race ahead.
        Task {
            if application.browser.core.state.setupCompleted != false {
                try? await Task.sleep(for: BrowserCloudSyncController.launchDelay)
            }
            await application.sync.start()
        }
        // Another device may have changed something while this Mac slept or the person was elsewhere.
        for (center, name) in [
            (NSWorkspace.shared.notificationCenter, NSWorkspace.didWakeNotification),
            (NotificationCenter.default, NSApplication.didBecomeActiveNotification),
        ] {
            center.addObserver(forName: name, object: nil, queue: .main) { [weak application] _ in
                MainActor.assumeIsolated { application?.sync.refresh() }
            }
        }
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.willSleepNotification, object: nil, queue: .main
        ) { [weak application] _ in
            MainActor.assumeIsolated {
                application?.intelligence?.ask.saveNow()
                OhmLocalArchiveQueue.flushAllPendingWrites()
            }
        }
        if !background { NSApp.activate(ignoringOtherApps: true) }
        openPending()
    }

    private func openPending() {
        let opens = pendingOpens
        let signIns = pendingSignIns
        let exchangeTokens = pendingCredentialExchangeTokens
        pendingOpens = []
        pendingSignIns = []
        pendingCredentialExchangeTokens = []
        if let running, !opens.isEmpty {
            Task { @MainActor in
                for open in opens {
                    await running.externalOpening.open(open.urls, handoff: open.handoff, isHandoff: open.isHandoff)
                }
            }
        }
        for signIn in signIns {
            openAuthenticationSession(signIn.url, window: signIn.windowID, declined: signIn.declined)
        }
        for token in exchangeTokens {
            handleCredentialExchange(token: token)
        }
    }

    // MARK: - Actions - Application

    /// A quit the application was asked for, which `finish` completes once the
    /// core allowed it and every edit is saved, or with false when it did not.
    /// Answers false when there is nothing to hold, before the launch finished
    /// or once the quit was finished, so the entry point quits at once.
    func requestQuit(finish: @escaping @MainActor (_ allowed: Bool) -> Void) -> Bool {
        guard let running else { return false }
        return running.quit.request { allowed in
            // No agent reaches a Ohm that is going.
            if allowed {
                running.commandLine.stop()
                OhmMacComputerScreen.describeBriefly()
                running.application.stopOhm()
            }
            finish(allowed)
        }
    }

    /// A quit the person asked for from the keyboard or the Quit menu item,
    /// which may ask them first. Before the launch finished it quits at once.
    func confirmPersonsQuit() {
        guard let running else {
            NSApp.terminate(nil)
            return
        }
        running.quit.confirmPersonsQuit()
    }

    /// A Dock click or `Open` with no Ohm window. An open window comes
    /// forward; with none, setup does while it holds the launch back, and
    /// otherwise the window the core names opens. Answers false when the shell
    /// is not running or is quitting.
    func reopen() -> Bool {
        guard let running, !running.quit.isQuitting else { return false }
        let application = running.application
        if let window = running.windows.windowToBringForward {
            window.bringForward()
        } else if let reopened = try? application.browser.core.query(
            WindowToReopen(windowIDs: application.stackedWindowIDs))
        {
            running.windows.open(.reopening(reopened.windowID), activation: .key)
        } else {
            running.windows.open(.initial, activation: .key)
        }
        NSApp.activate(ignoringOtherApps: true)
        return true
    }

    /// The Dock icon's menu: Ohm's window commands and Spaces, ahead of the
    /// window list and the items macOS adds itself.
    func dockMenu() -> NSMenu? {
        guard let running, !running.quit.isQuitting else { return nil }
        return running.dockMenu.menu()
    }

    func openExternal(_ urls: [URL], handoff: PageReference? = nil, isHandoff: Bool = false) -> Bool {
        let accepted = urls.filter {
            $0.isFileURL ? ExternalLocalDocument.accepts($0) : ExternalWebLink.accepts($0)
        }
        guard !accepted.isEmpty else { return true }
        guard let running else {
            pendingOpens.append(PendingOpen(urls: accepted, handoff: handoff, isHandoff: isHandoff))
            return true
        }
        Task { @MainActor in
            await running.externalOpening.open(accepted, handoff: handoff, isHandoff: isHandoff)
        }
        return true
    }

    func continueBrowsing(_ activity: NSUserActivity) -> Bool {
        if #available(macOS 26.0, *), let token = OhmVaultCXFImporter.importToken(from: activity) {
            handleCredentialExchange(token: token)
            return true
        }
        guard activity.activityType == NSUserActivityTypeBrowsingWeb, let url = activity.webpageURL,
            ExternalWebLink.accepts(url)
        else {
            return false
        }
        let reference = PageReference(handoff: url)
        return openExternal([reference?.page ?? url], handoff: reference, isHandoff: true)
    }

    private func handleCredentialExchange(token: UUID) {
        guard let running else {
            pendingCredentialExchangeTokens.append(token)
            return
        }
        let application = running.application
        OrbitSettingsWindowController.shared.show(application: application, destination: .passwords)
        Task { @MainActor in
            if #available(macOS 26.0, *) {
                await application.vault.imports.receive(token: token, browser: application.browser)
            }
        }
    }

    func openAuthenticationSession(
        _ url: URL, window windowID: UUID, declined: @escaping @MainActor () -> Void
    ) -> Bool {
        guard ExternalWebLink.accepts(url) else { return false }
        guard let running else {
            pendingSignIns.append(PendingSignIn(url: url, windowID: windowID, declined: declined))
            return true
        }
        Task { @MainActor in
            let opened = await running.externalOpening.openLink(url)
            if !opened { declined() }
        }
        return true
    }

    func closeAuthenticationSession(_ windowID: UUID) {}

    // MARK: - Actions - Engine windows

    /// The window open under the core's identity `id`, or with none, the
    /// window an engine surface with no window of its own is shown in.
    func window(for id: UUID?) -> NSWindow? {
        running?.windows.window(for: id)
    }

    /// Reserves the Ohm window that will host a browser the engine created
    /// for itself and names the Space its tabs belong to, as the core places
    /// them over the windows as AppKit stacks them.
    ///
    /// Ohm is one window. The browser's tabs join the window the person is
    /// using, and only one an extension asked for by name (`ownWindow`) opens
    /// another. Nothing is presented here: the engine creates the browser
    /// first and offers its tabs afterwards. The core declines a profile with
    /// no Space to host it, so the engine drops those tabs rather than routing
    /// them into an unrelated Space, an off-the-record profile once the
    /// private window is closed, and a Space that is locked or being deleted.
    func reserveEngineWindow(forProfile profileID: UUID, ownWindow: Bool) -> (window: UUID, space: UUID)? {
        guard let running, !running.quit.isQuitting else { return nil }
        let application = running.application
        guard
            let place = try? application.browser.core.query(
                EngineWindowPlacement(
                    profileID: profileID, ownWindow: ownWindow, windowIDs: application.stackedWindowIDs)),
            let window = place.windowID, let space = place.spaceID
        else { return nil }
        return (window, space)
    }

    /// Opens the window reserved for an engine-created browser, just before
    /// its first tab is offered for adoption, coming forward as `focused`
    /// says.
    func presentEngineWindow(_ windowID: UUID, space spaceID: UUID, focused: Bool) {
        guard let running, !running.quit.isQuitting else { return }
        let windows = running.windows
        if windows.isPrivateWindow(windowID) {
            if focused { windows.window(for: windowID)?.makeKeyAndOrderFront(nil) }
            return
        }
        windows.open(BrowserMacWindowRequest(id: windowID, kind: .normal), activation: focused ? .key : .background)
        guard windows.isBrowserWindowOpen(windowID) else { return }
        running.application.selectSpace(spaceID, in: windowID)
        if focused { NSApp.activate(ignoringOtherApps: true) }
    }
}
