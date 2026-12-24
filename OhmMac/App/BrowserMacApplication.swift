import AppKit
import SwiftUI
import UserNotifications

/// The application's services, which the Mac shell runs for whichever
/// engine's product owns the process, and the window content every product
/// shows.
@MainActor
final class BrowserMacApplication {
    let hostedNotificationCenter: BrowserHostedWebNotificationSystemCenter
    let browser: BrowserStore
    private(set) lazy var sync = BrowserSync(core: browser.core, cloud: cloudSync, ohm: ohm)
    private let cloudSync: BrowserCloudSyncController
    /// Keeps the filter lists content blocking uses up to date.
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
    /// The app's one passkey controller, for when the system gives Ohm its passkeys.
    let passkeyAccess: BrowserPasskeyAccessController
    /// Ohm Vault: Keychain-backed passkeys, agent access policies, CXF import, and audit log.
    let vault: OhmAgentVaultController
    let savedSignIns: SavedSignInWatch
    /// Ohm's Ask and Device Link, which hold nothing until first used.
    private(set) lazy var ohm: OhmIntelligenceHost = {
        let base = OhmIntelligenceHost.mac(self)
        return OhmIntelligenceHost { [weak self] in
            let made = base.activate()
            made.ask.isSpaceLocked = { [weak self] spaceID in
                guard let self else { return true }
                // A Space that is gone locks nothing, so its chats go on; a private window's stays out of reach.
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
            made.ask.spaceIDForTab = { [weak self] tabID in
                self?.browser.core.state.spaceID(forTab: tabID)
            }
            made.ask.homeSpaceID = { [weak self] spaceID in
                self.flatMap { spaceID.flatMap($0.browser.spaceModel)?.id ?? $0.browser.workspaceModel?.defaultSpaceID }
            }
            if let self {
                made.deviceLink.attachSync(core: self.browser.core)
                // An isolated launch keeps to itself.
                if !BrowserLaunchEnvironment.current.requiresIsolation { made.ask.followLinkedMacs() }
            }
            return made
        }
    }()
    let shortcuts: BrowserShortcutStore
    let softwareUpdates: BrowserSoftwareUpdateService
    let pagePoolRegistry: BrowserPagePoolRegistry
    /// Asks the core whether the app may quit, and the person about downloads
    /// in progress.
    let quitPreparation: BrowserQuitPreparation
    /// Whether the private window may close when the person asks: closing it
    /// ends private browsing, so the core asks every page it hosts, its Quick
    /// Windows' too.
    let privateWindowCloseGate: BrowserWindowCloseGate
    /// Answers the core's questions about every engine's downloads: where each
    /// file goes, and whether to keep one its engine warned about.
    let downloadPrompts: BrowserDownloadPrompts
    /// Confirms each download that finishes while the app is running.
    let downloadNotices: BrowserDownloadNotices
    /// Offers a switch to another engine for protected video, and a way back.
    let engineMoveNotices: BrowserEngineMoveNotices
    /// Lets the toolbar's controls show their own menus.
    let toolbarItemMenus = BrowserToolbarItemMenus()
    /// Follows the system's memory pressure for every window's pages; nil in
    /// an isolated launch, which leaves its pages alone.
    let memoryPressure: BrowserMemoryPressureMonitor?
    let startupBehavior: StartupBehavior
    /// The window that opens on `startupBehavior`: the frontmost of the
    /// windows the launch opened, or none when setup handed the launch the
    /// tabs to show. Every other window opens on the tab it left.
    var startupWindowID: UUID? = BrowserMacWindowRequest.initial.id
    /// The windows the launch opens on the Start Page instead, while it opens
    /// them, when the person chose not to reopen pages after a launch that
    /// ended while it reopened them.
    var startPageWindowIDs: Set<UUID> = []
    let presentsInstalledApplicationUI: Bool
    /// Whether a tool started Ohm in the background, so the launch's
    /// windows open without taking focus.
    let launchesInBackground: Bool
    /// The launch flags as the core reads them.
    let launchEnvironment: LaunchEnvironment

    /// Normal, non-private window models from front to back, followed by open ones whose native views have not
    /// attached yet, or only those that can show Space `spaceID`.
    func normalWindowModels(over spaceID: UUID? = nil) -> [BrowserMacWindowModel] {
        let stacked = stackedWindowIDs
        let pending = windowCoordinator.openWindowPages.map(\.windowID).filter { !stacked.contains($0) }
        return (stacked + pending).compactMap { windowCoordinator.existingModel(for: $0) }
            .filter { model in
                guard !model.isTemporary, !model.browser.isPrivateBrowsing else { return false }
                return spaceID.map { model.browser.spaceModel($0) != nil } ?? true
            }
    }

    /// The browser windows, frontmost first, by the identity each has in the
    /// core: the order AppKit stacks them in, then any it leaves out, such as
    /// a minimized one. The core's window decisions read them in this order.
    var stackedWindowIDs: [UUID] {
        let pools = [privatePages] + windowCoordinator.openWindowPages
        let windows = pools.compactMap { pool in pool.presentationWindow.map { (window: $0, id: pool.windowID) } }
        let stacked = NSApp.orderedWindows.compactMap { window in windows.first { $0.window === window }?.id }
        return stacked + windows.map(\.id).filter { !stacked.contains($0) }
    }

    /// - Parameters:
    ///   - secondEngine: An engine beside WebKit, which every composition
    ///     registers and new pages open on. It starts when a page needs it.
    ///   - reviewPersistenceID: The isolated store a review build of this
    ///     composition keeps, so each engine's review app has its own. A test
    ///     run the review build hosts keeps nothing, as in every other host.
    ///   - vault: The vault a test sets up, in place of the launch's own.
    init(
        secondEngine: (any NativeEngineBinding)? = nil,
        reviewPersistenceID: String = "core-native-ui-review",
        vault: OhmAgentVaultController? = nil
    ) throws {
        _ = BrowserPictureInPicturePresenter.installed
        #if OHM_REVIEW_BUILD
            // Tests and paired desktop comparisons each supply their own
            // isolated session. Ordinary review launches reopen the named one.
            let reviewLaunch = BrowserLaunchEnvironment.current
            if !reviewLaunch.isXCTestRuntime && !reviewLaunch.presentsDesktopComparison {
                BrowserLaunchEnvironment.applyReviewBuildDefaults(persistenceID: reviewPersistenceID)
            }
        #endif
        let launchEnvironment = BrowserLaunchEnvironment.current
        let usesIsolatedLaunch = launchEnvironment.requiresIsolation
        let usesEphemeralProfileStorage =
            launchEnvironment.usesEphemeralProfileStorage
        BrowserMacWebTextAssistancePreference.configure()
        let utilityDefaults: UserDefaults? = usesIsolatedLaunch ? nil : .standard
        presentsInstalledApplicationUI =
            launchEnvironment.presentsInstalledApplicationUI
        launchesInBackground = launchEnvironment.launchesInBackground
        let core = try BrowserStore.launchCore(for: launchEnvironment)
        var runsWebKitExtensions = false
        if #available(macOS 15.4, *) { runsWebKitExtensions = true }
        let webKit = WebKitEngineBinding(
            keepsProfilesInMemory: usesEphemeralProfileStorage, runsExtensions: runsWebKitExtensions)
        core.engines.register(webKit, isDefault: true)
        if let secondEngine { core.engines.register(secondEngine, isDefault: false) }
        // The core's device store keeps what an older release kept in its
        // defaults, carried once; the link preferences come first, since every
        // window's store reads them.
        BrowserDeviceAppearanceStore.shared.adopt(into: core, environment: launchEnvironment)
        let legacyDevice = BrowserLegacyDeviceDefaults.read(for: launchEnvironment)
        BrowserLinkPreferenceStore.adopt(legacyDevice.linkPreferences, into: core)
        // The page and download preferences come next, since every page reads
        // them.
        _ = try? core.send(legacyDevice.preferences)
        BrowserDefaultPageZoomStore.configure(core: core)
        BrowserWebKitFeatureFlagStore.configureForLaunch(usesIsolatedLaunch: usesIsolatedLaunch, core: core)
        BrowserPlatformDownloadPreferences.configure(core: core)
        let browser = try BrowserStore.production(core: core, launchEnvironment: launchEnvironment)
        // The search catalog carries the engines the Spaces chose before the
        // device kept one, so it restores once the stored session is open.
        BrowserSearchCatalog.restore(into: core)
        BrowserAppPreferenceStore.shared.bind(
            to: browser, legacy: LegacyAppPreferences.read(for: launchEnvironment))
        BrowserAppPreferenceStore.shared.reconcileWebKitSpellChecking()
        let privateBrowser = BrowserStore.privateBrowsing(core: core)
        let passkeyAccess = BrowserPasskeyAccessController(core: core)
        let vault = vault ?? OhmAgentVaultController(isolated: usesIsolatedLaunch, locks: core.credentialLocks)
        OhmAgentVaultController.active = vault
        savedSignIns = SavedSignInWatch(
            vault: browser.credentialVault, passkeys: vault.passkeyStore,
            locks: { [weak core] in core?.spaceLocks ?? [:] })
        if !usesIsolatedLaunch {
            savedSignIns.start(
                came: NSApplication.didBecomeActiveNotification, left: NSApplication.didResignActiveNotification)
        }
        let cloudSync =
            usesIsolatedLaunch
            ? BrowserCloudSyncController.isolated(core: core)
            : BrowserCloudSyncController(core: core)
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
        let sidebarDefaults: UserDefaults?
        if usesIsolatedLaunch, let isolationID = launchEnvironment.persistentIsolationID {
            sidebarDefaults = UserDefaults(
                suiteName: BrowserLaunchEnvironment.isolatedDefaultsSuiteName(isolationID: isolationID))
        } else {
            sidebarDefaults = utilityDefaults
        }
        // An isolated launch keeps its engine session state behind the same
        // boundary as Ohm's browser-session and sync owners.
        let tabStateArchive = BrowserTabStateArchive.forLaunch(launchEnvironment)
        // The engines publish to macOS Now Playing and handle its commands.
        // Ohm observes their sessions for its own media controls.
        let mediaSessions = BrowserMediaSessionStore()
        let isolatedSoftwareUpdateFeed =
            launchEnvironment.isolatedSoftwareUpdateFeedURL
        let updatePreferences =
            usesIsolatedLaunch && (launchEnvironment.persistentIsolationID == nil || isolatedSoftwareUpdateFeed != nil)
            ? nil : launchEnvironment.deviceDefaults
        let softwareUpdates = BrowserSoftwareUpdateService(
            isEnabled: presentsInstalledApplicationUI
                && (usesIsolatedLaunch
                    ? isolatedSoftwareUpdateFeed != nil : ProductIdentity.updateFeedBase != nil),
            preferences: updatePreferences,
            defaultChannel: isolatedSoftwareUpdateFeed.map { _ in .development },
            feedURLOverride: isolatedSoftwareUpdateFeed
        )
        if launchEnvironment.presentsShowcaseSession, let profileID = browser.shownSpace?.profileID {
            core.addShowcaseDownloads(profileID: profileID)
        }
        let pages = BrowserPagePool(
            browser: browser,
            usesEphemeralWebsiteDataStores: usesEphemeralProfileStorage,
            permissionCenter: permissionCenter,
            hostedNotificationCenter: hostedNotificationCenter,
            mediaSessionStore: mediaSessions,
            loadHTTPAuthenticationCredential: { protectionSpace, spaceID in
                try await browser.httpAuthenticationCredential(
                    for: protectionSpace,
                    in: spaceID
                )
            },
            saveHTTPAuthenticationCredential: { request, spaceID in
                try await browser.saveHTTPAuthenticationCredential(
                    username: request.username,
                    password: request.password,
                    protectionSpace: request.protectionSpace,
                    in: spaceID,
                    replacing: request.replacing
                )
            },
            tabStateArchive: tabStateArchive,
            openModifiedLink: { url, spaceID, selecting in
                browser.openModifiedLink(url, in: spaceID, selecting: selecting)
            },
            openPeek: { request in transientBrowsing.presentPeek(request) },
            handleLinkDrag: { transientBrowsing.handleLinkDrag($0) },
            splitLinkHost: browser.splitLinkHost,
            linkDestinationHost: BrowserLinkDestinationHost(browser: browser, spaceAccess: spaceAccess),
            activateHostedNotificationSource: { spaceID, tabID in
                browser.selectSpace(spaceID)
                browser.selectTab(tabID)
            }
        )
        let privatePages = BrowserPagePool(
            browser: privateBrowser,
            workspaceKind: .private,
            permissionCenter: permissionCenter,
            openModifiedLink: { url, spaceID, selecting in
                privateBrowser.openModifiedLink(url, in: spaceID, selecting: selecting)
            },
            openPeek: { request in privateTransientBrowsing.presentPeek(request) },
            handleLinkDrag: { privateTransientBrowsing.handleLinkDrag($0) },
            splitLinkHost: privateBrowser.splitLinkHost,
            linkDestinationHost: BrowserLinkDestinationHost(browser: privateBrowser, spaceAccess: spaceAccess)
        )
        browser.tabCopying = pages
        privateBrowser.tabCopying = privatePages
        let windowLayouts = BrowserWindowLayouts(defaults: sidebarDefaults)
        _ = try? core.send(AdoptSetupCompletion(completed: true))
        BrowserReleasePage.noteLaunch(in: core, environment: launchEnvironment)
        let startupBehavior = browser.startupBehavior(for: launchEnvironment)
        // The core carries what each window showed into its own records once;
        // launch cleanup then keeps every tab a saved window will show.
        windowLayouts.adoptLegacyRecords(into: core)
        browser.sweepAtLaunch()
        self.browser = browser
        defer {
            browser.family.spaceWent = { [weak self] in self?.ohm.activate().ask.spaceWent($0, to: $1) }
        }
        mediaSessions.silences = { [weak browser] tabID in
            browser?.core.state.workspaces.values.contains { workspace in
                workspace.spaces.models.contains { $0.tabs.model(tabID)?.placement == .agent }
            } == true
        }
        self.cloudSync = cloudSync
        filterLists = BrowserFilterListUpdater(core: core)
        let initialLayout = windowLayouts.layout(for: BrowserMacWindowRequest.initial.id)
        self.chrome = BrowserChromeState(
            sidebarIsPresented: initialLayout?.sidebarIsPresented ?? BrowserTabLayout.preferred.showsSidebar
        )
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
            let store = WebKitExtensionStore(
                binding: webKit,
                folder: usesEphemeralProfileStorage
                    ? nil
                    : try? BrowserStore.sessionDirectory(for: launchEnvironment)?.deletingLastPathComponent()
                        .appendingPathComponent("Extensions", isDirectory: true),
                windows: openWindows, isLocked: { [weak spaceAccess] in spaceAccess?.isLocked($0) ?? true })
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
        self.privateChrome = BrowserChromeState()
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
            usesIsolatedLaunch
            ? nil : BrowserMemoryPressureMonitor(core: core) { [pagePoolRegistry] in pagePoolRegistry.livePools }
        BrowserPictureInPicturePresenter.configure(
            findSourcePage: { [weak self] view in
                guard let self else { return nil }
                return ([privatePages] + pagePoolRegistry.livePools).lazy.flatMap(\.livePages).first { page in
                    view.isDescendant(of: page.nativeView)
                }
            })
        BrowserPageAutofill.openPasswords = { [weak self] in
            _ = $0
            self?.openPasswords()
        }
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
        memoryPressure?.ohmIntelligence = { [unowned self] in intelligence }
        memoryPressure?.start()
        if !usesIsolatedLaunch {
            let watcher = OhmMenuBarWatcher.shared
            watcher.browserPrivacyProvider = { [weak self] in
                guard let self else { return (true, true) }
                let isPrivate = self.privatePages.presentationWindow?.isKeyWindow == true
                let isLocked = self.browser.shownSpace.map(self.spaceAccess.isLocked) ?? false
                return (isPrivate, isLocked)
            }
            watcher.onOpenSettings = { [weak self] in
                guard let self else { return }
                let window = self.stackedWindowIDs.first ?? self.pages.windowID
                if let space = self.browser.shownSpace {
                    self.openSettings(.memory, for: BrowserSpaceRuntimeAssignment(space: space), in: window)
                } else {
                    self.openSettings(in: window)
                }
            }
            watcher.start()
        }
    }

    func browserWindowContent(_ model: BrowserMacWindowModel) -> some View {
        BrowserMacWindowScene(
            model: model, coordinator: windowCoordinator,
            pagePoolRegistry: pagePoolRegistry, spaceAccess: spaceAccess,
            startupBehavior: startPageWindowIDs.contains(model.id)
                ? .showStartPage : model.id == startupWindowID ? startupBehavior : .lastActiveTab,
            shortcuts: shortcuts, softwareUpdates: softwareUpdates
        )
        .environment(softwareUpdates)
        .environment(vault)
        .environment(ohm)
        .environment(browser.core)
        .environment(browser.core.engines)
        .environment(sync)
        .environment(\.filterListUpdater, filterLists)
    }

    var privateWindowContent: some View {
        BrowserRootView(
            browser: privateBrowser,
            pages: privatePages,
            chrome: privateChrome,
            transientBrowsing: privateTransientBrowsing,
            spaceAccess: spaceAccess,
            startupBehavior: .lastActiveTab,
            shortcuts: shortcuts
        )
        .environment(softwareUpdates)
        .environment(vault)
        .environment(privateBrowser.core)
        .environment(privateBrowser.core.engines)
        .frame(minHeight: BrowserMacWindowKind.browserMinimumContentSize.height)
        .preferredColorScheme(.dark)
        .environment(\.filterListUpdater, filterLists)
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
                }
            )
        )
    }

    /// Keeps the browser windows open now, as AppKit stacks them, for the
    /// next launch to reopen. Sent once a quit is allowed, before any window
    /// closes as the app goes; the core saves them before it returns.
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
