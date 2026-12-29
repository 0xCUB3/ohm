import AppKit
import OhmMemory
import SwiftUI
import UserNotifications

/// Application services run by the Mac shell and the window content every engine product shows.
@MainActor
final class BrowserMacApplication {
    let hostedNotificationCenter: BrowserHostedWebNotificationSystemCenter
    let browser: BrowserStore
    private(set) lazy var sync = BrowserSync(core: browser.core, cloud: cloudSync, ohm: ohm)
    let cloudSync: BrowserCloudSyncController
    let filterLists: BrowserFilterListUpdater
    let pages: BrowserPagePool
    let chrome: BrowserChromeState
    let transientBrowsing: BrowserTransientBrowsingCoordinator
    let windowCoordinator: BrowserMacWindowCoordinator
    private let pictureInPictureActivity: BrowserMacPictureInPictureActivity
    let privateBrowser: BrowserStore
    let privatePages: BrowserPagePool
    let privateChrome: BrowserChromeState
    let privateTransientBrowsing: BrowserTransientBrowsingCoordinator
    let spaceAccess: BrowserSpaceAccessController
    let passkeyAccess: BrowserPasskeyAccessController
    let vault: OhmAgentVaultController
    let savedSignIns: SavedSignInWatch
    /// Ohm's Ask and Device Link, which hold nothing until first used.
    private(set) lazy var ohm: OhmIntelligenceHost = {
        let base = OhmIntelligenceHost.mac(self)
        return OhmIntelligenceHost { [weak self] in
            let made = base.activate()
            made.ask.isPrivateSpace = { [weak self] spaceID in
                guard let self else { return true }
                return self.browser.core.state.workspaces.values.contains { workspace in
                    workspace.kind.isPrivate && workspace.spaces.models.contains { $0.id == spaceID }
                }
            }
            made.ask.isSpaceLocked = { [weak self] spaceID in
                guard let self else { return true }
                // A Space that is gone locks nothing so chats go on; a private window's stays out of reach.
                return self.browser.spaceModel(spaceID).map(self.spaceAccess.isLocked)
                    ?? (self.browser.core.state.space(spaceID) != nil)
            }
            if let self {
                made.ask.sites = OrbitAskSites(core: self.browser.core, isLocked: self.spaceAccess.isLocked)
            }
            made.ask.onThreadOver = { [weak self] threadID in
                self?.browser.closeAgentTabs(of: threadID, keepingShown: true)
            }
            made.ask.trustDialChanged = { [weak self] in self?.vault.fullAccess.modeChanged(asks: $0) }
            made.ask.memoryPressure = { [weak self] in self?.memoryPressure?.currentMemoryPressure() ?? .normal }
            made.ask.spaceIDForTab = { [weak self] tabID in self?.browser.core.state.spaceID(forTab: tabID) }
            made.ask.homeSpaceID = { [weak self] spaceID in
                self.flatMap { spaceID.flatMap($0.browser.spaceModel)?.id ?? $0.browser.workspaceModel?.defaultSpaceID }
            }
            if let self {
                made.deviceLink.attachSync(core: self.browser.core)
                if !BrowserLaunchEnvironment.current.requiresIsolation, OhmAIFeatures.shared.isEnabled {
                    made.ask.followLinkedMacs()
                }
            }
            return made
        }
    }()
    private(set) lazy var diagnostics = OhmMacDiagnosticsService(application: self)
    let shortcuts: BrowserShortcutStore
    let softwareUpdates: BrowserSoftwareUpdateService
    let pagePoolRegistry: BrowserPagePoolRegistry
    let quitPreparation: BrowserQuitPreparation
    let privateWindowCloseGate: BrowserWindowCloseGate
    let downloadPrompts: BrowserDownloadPrompts
    let downloadNotices: BrowserDownloadNotices
    let engineMoveNotices: BrowserEngineMoveNotices
    let toolbarItemMenus = BrowserToolbarItemMenus()
    let memoryPressure: BrowserMemoryPressureMonitor?
    let startupBehavior: StartupBehavior
    var startupWindowID: UUID? = BrowserMacWindowRequest.initial.id
    var startPageWindowIDs: Set<UUID> = []
    /// The one window that shows setup.
    private let setupWindow = BrowserMacSetupWindow()
    let presentsInstalledApplicationUI: Bool
    let launchesInBackground: Bool
    let launchEnvironment: LaunchEnvironment
    private var lastObservedAIEnabled = OhmAIFeatures.shared.isEnabled
    private var isObservingAIFeatures = false

    /// Normal, non-private window models from front to back, optionally filtered to those showing `spaceID`.
    func normalWindowModels(over spaceID: UUID? = nil) -> [BrowserMacWindowModel] {
        let stacked = stackedWindowIDs
        let stackedSet = Set(stacked)
        let pending = windowCoordinator.openWindowPages.map(\.windowID).filter { !stackedSet.contains($0) }
        return (stacked + pending).compactMap { windowCoordinator.existingModel(for: $0) }.filter { model in
            !model.isTemporary && !model.browser.isPrivateBrowsing
                && (spaceID.map { model.browser.spaceModel($0) != nil } ?? true)
        }
    }

    /// Browser window IDs ordered frontmost first, followed by any omitted from `NSApp.orderedWindows`.
    var stackedWindowIDs: [UUID] {
        let windows = ([privatePages] + windowCoordinator.openWindowPages).compactMap { pool in
            pool.presentationWindow.map { (window: $0, id: pool.windowID) }
        }
        let stacked = NSApp.orderedWindows.compactMap { window in windows.first { $0.window === window }?.id }
        let stackedSet = Set(stacked)
        return stacked + windows.map(\.id).filter { !stackedSet.contains($0) }
    }

    init(
        secondEngine: (any NativeEngineBinding)? = nil,
        reviewPersistenceID: String = "core-native-ui-review",
        vault: OhmAgentVaultController? = nil
    ) throws {
        _ = BrowserPictureInPicturePresenter.installed
        #if OHM_REVIEW_BUILD
            let reviewLaunch = BrowserLaunchEnvironment.current
            if !reviewLaunch.isXCTestRuntime && !reviewLaunch.presentsDesktopComparison {
                BrowserLaunchEnvironment.applyReviewBuildDefaults(persistenceID: reviewPersistenceID)
            }
        #endif
        let launchEnvironment = BrowserLaunchEnvironment.current
        let isolated = launchEnvironment.requiresIsolation
        let ephemeral = launchEnvironment.usesEphemeralProfileStorage
        BrowserMacWebTextAssistancePreference.configure()
        let utilityDefaults: UserDefaults? = isolated ? nil : .standard
        presentsInstalledApplicationUI = launchEnvironment.presentsInstalledApplicationUI
        launchesInBackground = launchEnvironment.launchesInBackground
        let core = try BrowserStore.launchCore(for: launchEnvironment)
        var runsWebKitExtensions = false
        if #available(macOS 15.4, *) { runsWebKitExtensions = true }
        let webKit = WebKitEngineBinding(keepsProfilesInMemory: ephemeral, runsExtensions: runsWebKitExtensions)
        core.engines.register(webKit, isDefault: true)
        if let secondEngine { core.engines.register(secondEngine, isDefault: false) }
        // Adopt legacy defaults before stores read link, page, and download preferences.
        BrowserDeviceAppearanceStore.shared.adopt(into: core, environment: launchEnvironment)
        let legacyDevice = BrowserLegacyDeviceDefaults.read(for: launchEnvironment)
        BrowserLinkPreferenceStore.adopt(legacyDevice.linkPreferences, into: core)
        _ = try? core.send(legacyDevice.preferences)
        BrowserDefaultPageZoomStore.configure(core: core)
        BrowserWebKitFeatureFlagStore.configureForLaunch(usesIsolatedLaunch: isolated, core: core)
        BrowserPlatformDownloadPreferences.configure(core: core)
        let browser = try BrowserStore.production(core: core, launchEnvironment: launchEnvironment)
        BrowserSearchCatalog.restore(into: core)
        BrowserAppPreferenceStore.shared.bind(to: browser, legacy: LegacyAppPreferences.read(for: launchEnvironment))
        BrowserAppPreferenceStore.shared.reconcileWebKitSpellChecking()
        let privateBrowser = BrowserStore.privateBrowsing(core: core)
        let passkeyAccess = BrowserPasskeyAccessController(core: core)
        let vault = vault ?? OhmAgentVaultController(isolated: isolated, locks: core.credentialLocks)
        OhmAgentVaultController.active = vault
        savedSignIns = SavedSignInWatch(
            vault: browser.credentialVault, passkeys: vault.passkeyStore,
            locks: { [weak core] in core?.spaceLocks ?? [:] })
        if !isolated {
            savedSignIns.start(
                came: NSApplication.didBecomeActiveNotification, left: NSApplication.didResignActiveNotification)
        }
        let cloudSync =
            isolated ? BrowserCloudSyncController.isolated(core: core) : BrowserCloudSyncController(core: core)
        let transientBrowsing = BrowserTransientBrowsingCoordinator()
        let privateTransientBrowsing = BrowserTransientBrowsingCoordinator()
        let spaceAccess = BrowserSpaceAccessController(core: core)
        vault.spaceLockChecker = { [weak browser, weak spaceAccess] spaceID in
            guard let browser, let spaceAccess, let space = browser.spaceModel(spaceID) else { return true }
            return spaceAccess.isLocked(space)
        }
        Task(priority: .utility) {
            [vault, vaultStore = browser.credentialVault, spaces = browser.spaceModels.map(\.id)] in
            // Defer legacy policy migration past first window paint so launch avoids Keychain contention.
            try? await Task.sleep(for: .milliseconds(500))
            await vault.adoptSpacePolicies(of: vaultStore, spaces: spaces)
        }
        let permissionCenter = BrowserSitePermissionCenter(core: core)
        permissionCenter.adoptLegacyRecords(legacyDevice.sitePermissions)
        let hostedNotificationCenter = BrowserHostedWebNotificationSystemCenter()
        self.hostedNotificationCenter = hostedNotificationCenter
        let sidebarDefaults: UserDefaults? =
            if isolated, let id = launchEnvironment.persistentIsolationID {
                UserDefaults(suiteName: BrowserLaunchEnvironment.isolatedDefaultsSuiteName(isolationID: id))
            } else {
                utilityDefaults
            }
        let mediaSessions = BrowserMediaSessionStore()
        let isolatedFeed = launchEnvironment.isolatedSoftwareUpdateFeedURL
        let updatePreferences =
            isolated && (launchEnvironment.persistentIsolationID == nil || isolatedFeed != nil)
            ? nil : launchEnvironment.deviceDefaults
        let softwareUpdates = BrowserSoftwareUpdateService(
            isEnabled: presentsInstalledApplicationUI
                && (isolated ? isolatedFeed != nil : ProductIdentity.updateFeedBase != nil),
            preferences: updatePreferences,
            defaultChannel: isolatedFeed.map { _ in .development },
            feedURLOverride: isolatedFeed)
        if launchEnvironment.presentsShowcaseSession, let profileID = browser.shownSpace?.profileID {
            core.addShowcaseDownloads(profileID: profileID)
        }
        let pages = BrowserPagePool(
            browser: browser, usesEphemeralWebsiteDataStores: ephemeral, permissionCenter: permissionCenter,
            hostedNotificationCenter: hostedNotificationCenter, mediaSessionStore: mediaSessions,
            loadHTTPAuthenticationCredential: { protectionSpace, spaceID in
                try await browser.httpAuthenticationCredential(for: protectionSpace, in: spaceID)
            },
            saveHTTPAuthenticationCredential: { request, spaceID in
                try await browser.saveHTTPAuthenticationCredential(
                    username: request.username, password: request.password,
                    protectionSpace: request.protectionSpace, in: spaceID, replacing: request.replacing)
            },
            tabStateArchive: BrowserTabStateArchive.forLaunch(launchEnvironment),
            openModifiedLink: { browser.openModifiedLink($0, in: $1, selecting: $2) },
            openPeek: { transientBrowsing.presentPeek($0) },
            handleLinkDrag: { transientBrowsing.handleLinkDrag($0) },
            splitLinkHost: browser.splitLinkHost,
            linkDestinationHost: BrowserLinkDestinationHost(browser: browser, spaceAccess: spaceAccess),
            activateHostedNotificationSource: { spaceID, tabID in
                browser.selectSpace(spaceID)
                browser.selectTab(tabID)
            })
        let privatePages = BrowserPagePool(
            browser: privateBrowser, workspaceKind: .private, permissionCenter: permissionCenter,
            openModifiedLink: { privateBrowser.openModifiedLink($0, in: $1, selecting: $2) },
            openPeek: { privateTransientBrowsing.presentPeek($0) },
            handleLinkDrag: { privateTransientBrowsing.handleLinkDrag($0) },
            splitLinkHost: privateBrowser.splitLinkHost,
            linkDestinationHost: BrowserLinkDestinationHost(browser: privateBrowser, spaceAccess: spaceAccess))
        (browser.tabCopying, privateBrowser.tabCopying) = (pages, privatePages)
        let windowLayouts = BrowserWindowLayouts(defaults: sidebarDefaults)
        let forcesOnboarding =
            launchEnvironment.forcesOnboardingWelcome
            || launchEnvironment.forcesMacOnboardingSetup
            || launchEnvironment.forcesMobileOnboardingSetup
        let launchPlan = try? core.query(LaunchWindows(environment: launchEnvironment.coreEnvironment))
        let hasRealSpaces = browser.workspaceModel?.isDisposableSeed == false
        let alreadyCompleted =
            legacyDevice.setupCompleted
            || hasRealSpaces
            || (launchPlan != nil && launchPlan?.setup == nil)
            || (isolated && !forcesOnboarding)
        _ = try? core.send(AdoptSetupCompletion(completed: !forcesOnboarding && alreadyCompleted))
        BrowserReleasePage.noteLaunch(in: core, environment: launchEnvironment)
        let startupBehavior = browser.startupBehavior(for: launchEnvironment)
        windowLayouts.adoptLegacyRecords(into: core)
        browser.sweepAtLaunch()
        self.browser = browser
        defer {
            browser.family.spaceWent = { [weak self] in
                guard OhmAIFeatures.shared.isEnabled else { return }
                self?.ohm.activate().ask.spaceWent($0, to: $1)
            }
        }
        mediaSessions.silences = { [weak browser] tabID in
            browser?.core.state.workspaces.values.contains { workspace in
                workspace.spaces.models.contains { $0.tabs.model(tabID)?.placement == .agent }
            } == true
        }
        self.cloudSync = cloudSync
        filterLists = BrowserFilterListUpdater(core: core)
        let initialLayout = windowLayouts.layout(for: BrowserMacWindowRequest.initial.id)
        chrome = BrowserChromeState(
            sidebarIsPresented: initialLayout?.sidebarIsPresented ?? BrowserTabLayout.preferred.showsSidebar)
        self.transientBrowsing = transientBrowsing
        let windowCoordinator = BrowserMacWindowCoordinator(
            browser: browser, pages: pages, spaceAccess: spaceAccess, windowLayouts: windowLayouts,
            utilityDefaults: utilityDefaults)
        self.windowCoordinator = windowCoordinator
        let openWindows: @MainActor () -> [BrowserPagePool] = { [weak windowCoordinator] in
            windowCoordinator?.orderedWindowPages ?? []
        }
        var extensionPlaces: [any BrowserExtensionPlace] = []
        if #available(macOS 15.4, *) {
            let folder =
                ephemeral
                ? nil
                : try? BrowserStore.sessionDirectory(for: launchEnvironment)?.deletingLastPathComponent()
                    .appendingPathComponent("Extensions", isDirectory: true)
            let store = WebKitExtensionStore(
                binding: webKit, folder: folder, windows: openWindows,
                isLocked: { [weak spaceAccess] in spaceAccess?.isLocked($0) ?? true })
            webKit.extensions = store
            extensionPlaces.append(store)
        }
        extensionPlaces += core.engines.natives.values.compactMap {
            ($0 as? any BrowserExtensionPlaceProviding)?.extensionPlace
        }
        if !extensionPlaces.isEmpty {
            core.engines.extensions = BrowserExtensions(places: extensionPlaces, core: core, windows: openWindows)
        }
        pictureInPictureActivity = BrowserMacPictureInPictureActivity(spaceAccess: spaceAccess) {
            [weak privatePages, weak windowCoordinator] window in
            if let privatePages, privatePages.presentationWindow === window { return privatePages }
            return windowCoordinator?.openWindowPages.first { $0.presentationWindow === window }
        }
        self.privateBrowser = privateBrowser
        privateChrome = BrowserChromeState()
        self.privateTransientBrowsing = privateTransientBrowsing
        self.spaceAccess = spaceAccess
        let shortcuts = BrowserShortcutStore(core: core, legacyOverrides: legacyDevice.shortcuts)
        if let layout = BrowserShortcutKeyboardLayout.current { shortcuts.adoptShiftedDigits(layout.shiftedDigits) }
        self.shortcuts = shortcuts
        self.passkeyAccess = passkeyAccess
        self.vault = vault
        self.softwareUpdates = softwareUpdates
        self.pages = pages
        self.privatePages = privatePages
        pagePoolRegistry = BrowserPagePoolRegistry(primary: pages, spaceAccess: spaceAccess)
        quitPreparation = BrowserQuitPreparation(core: core) {
            browser.family.activeSpaceDeletions.union(privateBrowser.family.activeSpaceDeletions)
        }
        privateWindowCloseGate = BrowserWindowCloseGate(core: core) { [windowID = privateBrowser.windowID] in
            PrepareToCloseWindows(requestID: UUID(), windowIDs: [windowID])
        }
        downloadNotices = BrowserDownloadNotices(core: core, access: spaceAccess)
        engineMoveNotices = BrowserEngineMoveNotices(core: core)
        let downloadDialogs = BrowserDialogPresenter()
        downloadPrompts = BrowserDownloadPrompts(core: core) { asked, dismissal in
            let spaceName = asked.spaceID.flatMap {
                browser.spaceModel($0)?.settings.name ?? privateBrowser.spaceModel($0)?.settings.name
            }
            return await downloadDialogs.approveDownload(asked, spaceName: spaceName, dismissal: dismissal)
        }
        self.startupBehavior = startupBehavior
        self.launchEnvironment = launchEnvironment.coreEnvironment
        memoryPressure =
            isolated
            ? nil : BrowserMemoryPressureMonitor(core: core) { [pagePoolRegistry] in pagePoolRegistry.livePools }
        BrowserPictureInPicturePresenter.configure(findSourcePage: { [weak self] view in
            guard let self else { return nil }
            return ([privatePages] + pagePoolRegistry.livePools).lazy.flatMap(\.livePages).first {
                view.isDescendant(of: $0.nativeView)
            }
        })
        BrowserPageAutofill.openPasswords = { [weak self] _ in self?.openPasswords() }
        OrbitSettingsPlatform.openPasswords = { [weak self] in self?.openPasswords() }
        BrowserPage.importPasskeys = { [weak self] page in
            guard let self, let window = page.host?.windowID, let space = browser.spaceModel(page.spaceID) else {
                return
            }
            openSettings(.passwords, for: BrowserSpaceRuntimeAssignment(space: space), in: window)
        }
        browser.family.configureSpaceDataCleanup(pagePoolRegistry, from: browser)
        core.syncJournalChangeHandler = { [weak self] in
            Task { @MainActor in self?.sync.localChangesDidStage() }
        }
        memoryPressure?.ohmIntelligence = { [unowned self] in OhmAIFeatures.shared.isEnabled ? intelligence : nil }
        memoryPressure?.onRelieve = { [unowned self] _ in
            OhmOhmBrowserBridge.reapIdleAgentTabsAggressively(in: self)
        }
        memoryPressure?.start()
        // Clearing Context Awareness forgets what it taught, even before anyone opens Agents.
        Task(priority: .utility) { [vault = OhmLocalMemoryBackend().vault] in
            await ContextBlockStore.shared.linkActivityMemory(to: vault)
        }
        if !isolated {
            if OhmAIFeatures.shared.isEnabled {
                startMenuBarWatcher()
                if OhmMacAskBackend.hasPersistedBackgroundWork() {
                    Task { @MainActor [weak self] in self?.ohm.wakeBackgroundWorkIfNeeded() }
                }
            } else {
                Task { @MainActor in (NSApp.mainMenu as? BrowserMacMainMenu)?.shell?.commandLine?.stop() }
            }
            observeAIFeatures()
        }
    }

    private var commandLineHost: OhmMacExternalAgentHost? {
        (NSApp.mainMenu as? BrowserMacMainMenu)?.shell?.commandLine
    }

    private func startMenuBarWatcher() {
        let watcher = OhmMenuBarWatcher.shared
        watcher.browserPrivacyProvider = { [weak self] in
            guard let self else { return (true, true) }
            return (
                self.privatePages.presentationWindow?.isKeyWindow == true,
                self.browser.shownSpace.map(self.spaceAccess.isLocked) ?? false
            )
        }
        watcher.onOpenSettings = { [weak self] in
            guard let self, OhmAIFeatures.shared.isEnabled else { return }
            let window = self.stackedWindowIDs.first ?? self.pages.windowID
            if let space = self.browser.shownSpace {
                self.openSettings(.memory, for: BrowserSpaceRuntimeAssignment(space: space), in: window)
            } else {
                self.openSettings(in: window)
            }
        }
        watcher.onAskHistory = { [weak self] in self?.askAboutHistory($0) }
        watcher.start()
    }

    /// Opens a new chat with `prompt` in its field, for the person to send. A draft already there stays as it is.
    private func askAboutHistory(_ prompt: String) {
        guard OhmAIFeatures.shared.isEnabled,
            let windows = (NSApp.mainMenu as? BrowserMacMainMenu)?.shell?.windows
        else { return }
        NSApp.activate()
        guard let context = windows.contextBringingBrowserWindowForward(), !context.browser.isPrivateBrowsing,
            let space = context.browser.shownSpace, !spaceAccess.isLocked(space)
        else { return }
        let ask = ohm.activate().ask
        ask.clearNotificationDestination(in: context.windowID)
        ask.showNew(in: space.id)
        if ask.draft(for: space.id).isEmpty { ask.setDraft(prompt, for: space.id) }
        context.chrome.dismissCommandPalette()
        openAsk(in: context.browser)
        context.pages.select()
    }

    private func observeAIFeatures() {
        guard !isObservingAIFeatures else { return }
        isObservingAIFeatures = true
        trackAIFeatures()
    }

    private func trackAIFeatures() {
        withObservationTracking {
            let enabled = OhmAIFeatures.shared.isEnabled
            if enabled != lastObservedAIEnabled {
                lastObservedAIEnabled = enabled
                applyAIFeaturesEnabled(enabled)
            }
        } onChange: { [weak self] in
            Task { @MainActor in self?.trackAIFeatures() }
        }
    }

    private func applyAIFeaturesEnabled(_ enabled: Bool) {
        if enabled {
            guard !BrowserLaunchEnvironment.current.requiresIsolation else { return }
            startMenuBarWatcher()
            commandLineHost?.start()
            ohm.resumeHostingIfChosen()
            ohm.intelligence?.ask.followLinkedMacs()
            ohm.wakeBackgroundWorkIfNeeded()
        } else {
            OhmMenuBarWatcher.shared.stop()
            commandLineHost?.stop()
            for model in normalWindowModels() {
                model.chrome.askDrawerRequest = nil
                model.chrome.isAskDrawerPresented = false
            }
            Task { @MainActor [weak self] in await self?.ohm.suspendForAIDisabled() }
        }
    }

    func browserWindowContent(_ model: BrowserMacWindowModel) -> some View {
        let windowStartupBehavior: StartupBehavior =
            startPageWindowIDs.contains(model.id)
            ? .showStartPage : model.id == startupWindowID ? startupBehavior : .lastActiveTab
        if windowStartupBehavior == .showStartPage {
            model.browser.presentStartPageForLaunch()
        }
        if !model.isTemporary { setupWindow.claim(model, in: windowCoordinator) }
        return BrowserMacWindowScene(
            model: model, coordinator: windowCoordinator, pagePoolRegistry: pagePoolRegistry, spaceAccess: spaceAccess,
            startupBehavior: .lastActiveTab,
            shortcuts: shortcuts, softwareUpdates: softwareUpdates
        )
        .environment(softwareUpdates).environment(vault).environment(ohm).environment(browser.core)
        .environment(browser.core.engines).environment(sync).environment(\.filterListUpdater, filterLists)
        .browserSetupOverlay(browser: browser, sync: sync, ohm: ohm) { [setupWindow, id = model.id] in
            setupWindow.id == id
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) {
            [setupWindow, windowCoordinator] note in
            guard !model.isTemporary, let closing = note.object as? NSWindow else { return }
            setupWindow.handOver(from: closing, to: model, in: windowCoordinator)
        }
    }

    var privateWindowContent: some View {
        BrowserRootView(
            browser: privateBrowser, pages: privatePages, chrome: privateChrome,
            transientBrowsing: privateTransientBrowsing, spaceAccess: spaceAccess,
            startupBehavior: .lastActiveTab, shortcuts: shortcuts
        )
        .environment(softwareUpdates).environment(vault).environment(privateBrowser.core)
        .environment(privateBrowser.core.engines).environment(\.filterListUpdater, filterLists)
        .frame(minHeight: BrowserMacWindowKind.browserMinimumContentSize.height)
        .preferredColorScheme(.dark)
        .background(
            BrowserMacWindowAttachment(
                attach: { window in
                    self.privatePages.bindNativeWindow(window)
                    self.privatePages.setWindowFocused(window.isKeyWindow)
                },
                focusChanged: { self.privatePages.setWindowFocused($0) },
                close: {
                    self.privatePages.setWindowFocused(false)
                    self.privatePages.bindNativeWindow(nil)
                }))
    }

    func rememberWindowsForLaunch() {
        _ = try? browser.core.send(RememberWindowsForLaunch(windowIDs: stackedWindowIDs))
    }

    func closePrivateBrowsingWindow() {
        privatePages.closePrivateBrowsingSession(
            privateBrowser.spaceModels.map(BrowserSpaceRuntimeAssignment.init(space:)))
        privateBrowser.resetPrivateBrowsingSession()
        privateChrome.dismissCommandPalette()
        privateTransientBrowsing.dismissPeek()
    }
}

/// The browser window that shows setup, which is one however many are open. Another takes it over as it closes.
@Observable
@MainActor
private final class BrowserMacSetupWindow {
    // MARK: - Variables

    private(set) var id: UUID?

    // MARK: - Actions

    /// Gives setup to `model`'s window, unless one that is open has it.
    func claim(_ model: BrowserMacWindowModel, in coordinator: BrowserMacWindowCoordinator) {
        guard id.flatMap(coordinator.existingModel) == nil else { return }
        id = model.id
    }

    /// Gives setup to `model`'s window when the one that has it is `closing`.
    func handOver(
        from closing: NSWindow, to model: BrowserMacWindowModel, in coordinator: BrowserMacWindowCoordinator
    ) {
        guard let id, id != model.id else { return }
        // The coordinator may have let the window go before the notice of its closing gets here.
        let owner = coordinator.existingModel(for: id)
        if owner == nil || owner?.window === closing { self.id = model.id }
    }
}
