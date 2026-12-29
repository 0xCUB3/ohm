import AuthenticationServices
import OhmCore
import OhmDeviceLink
import OhmMemory
import SwiftUI
import UIKit

@main
struct OhmMobileApp: App {
    @UIApplicationDelegateAdaptor private var delegate: OhmMobileDelegate
    @State private var launch = BrowserApplicationLaunch { try BrowserMobileApplication() }
    @AppStorage(OhmMobileAccentColor.storageKey) private var accentColor = OhmMobileAccentColor.ohm
    @Environment(\.scenePhase) private var scenePhase

    /// The Macs whose chats to keep up to date: all of them while Ohm is on screen.
    private var followedMacs: [UUID] {
        scenePhase == .background ? [] : launch.value?.ohm.intelligence?.deviceLink.pairedMacs.map(\.id) ?? []
    }

    var body: some Scene {
        WindowGroup(for: MobileWindowRequest.self) { $request in
            Group {
                if let application = launch.value, application.presentsInstalledApplicationUI {
                    application.windowContent(id: request.id)
                } else if launch.failure != nil {
                    BrowserLaunchRecoveryView(launch: launch)
                } else {
                    EmptyView()
                }
            }
            .tint(accentColor.tintColor)
            .environment(\.ohmAccent, accentColor.tintColor ?? .accentColor)
        } defaultValue: {
            MobileWindowRequest()
        }
        .onChange(of: accentColor, initial: true) { _, next in Self.applyWindowTint(next) }
        .onChange(of: followedMacs, initial: true) { _, macs in launch.value?.follow(macs) }
        .onChange(of: scenePhase, initial: true) { _, phase in
            if phase == .active {
                Self.applyWindowTint(accentColor)
                launch.value?.warmTailscaleIfNeeded()
            } else if phase == .background {
                launch.value?.resetTailscaleWarmThrottle()
            }
            launch.value?.agentRuns.setOnScreen(phase == .active)
        }
        .onChange(of: OhmAIFeatures.shared.isEnabled) {
            launch.value?.agentRuns.setOnScreen(scenePhase == .active)
        }
        .backgroundTask(.appRefresh(MobileAgentRuns.refreshTask)) { await MobileAgentRuns.current?.refresh() }
        .commands {
            if let application = launch.value {
                MobileBrowserCommands(shortcuts: application.shortcuts)
            }
        }
    }

    @MainActor
    private static func applyWindowTint(_ accent: OhmMobileAccentColor) {
        let color = accent.tintColor.map(UIColor.init) ?? UIColor(named: "AccentColor")
        for scene in UIApplication.shared.connectedScenes {
            guard let windowScene = scene as? UIWindowScene else { continue }
            for window in windowScene.windows {
                window.tintColor = color
            }
        }
    }
}

@MainActor
private final class BrowserMobileApplication {
    let browser: BrowserStore
    let sync: BrowserSync
    let filterLists: BrowserFilterListUpdater
    let pages: MobileBrowserPageStore
    let spaceAccess: BrowserSpaceAccessController
    let vault: OhmAgentVaultController
    let savedSignIns: SavedSignInWatch
    let shortcuts: BrowserShortcutStore
    let permissionCenter: BrowserSitePermissionCenter
    let pageStoreRegistry: MobileBrowserPageStoreRegistry
    let mediaSessions: BrowserMediaSessionStore
    let ohm: OhmIntelligenceHost
    let agentRuns: MobileAgentRuns
    let downloads: MobileBrowserDownloads
    let privateDownloads: MobileBrowserDownloads
    let downloadNotices: BrowserDownloadNotices
    let tabStateArchive: (any BrowserTabStateArchiving)?
    let windowLayouts: BrowserWindowLayouts
    let startupBehavior: StartupBehavior
    let usesEphemeralWebsiteDataStores: Bool
    let presentsInstalledApplicationUI: Bool
    let memoryPressure: BrowserMemoryPressureMonitor
    private var following: Task<Void, Never>?

    init() throws {
        #if OHM_REVIEW_BUILD
            BrowserLaunchEnvironment.applyReviewBuildDefaults(persistenceID: "core-native-ui-review")
        #endif
        let launchEnvironment = BrowserLaunchEnvironment.current
        let usesIsolatedLaunch = launchEnvironment.requiresIsolation
        BrowserAutomaticQuoteSubstitutionPreference.registerDefault()
        presentsInstalledApplicationUI = launchEnvironment.presentsInstalledApplicationUI
        let core = try BrowserStore.launchCore(for: launchEnvironment)
        let spaceAccess = BrowserSpaceAccessController(core: core)
        @MainActor
        final class MobileAskBox {
            var read: ((BrowserAskPageContext) async -> String?)?
            var access: ((BrowserAskTurnRequest) -> OhmFoundationModelsAskBackend.BrowserAccess?)?
            var attachedTabs: ((BrowserAskPageContext) async -> [RemoteChatAttachedTab])?
        }
        let mobileAsk = MobileAskBox()
        let ohm = OhmIntelligenceHost { [weak core, weak spaceAccess, mobileAsk] in
            let isPrivateSpace: (UUID) -> Bool = { [weak core] spaceID in
                guard let core else { return true }
                return core.state.workspaces.values.contains {
                    $0.kind.isPrivate && $0.spaces.model(spaceID) != nil
                }
            }
            let intelligence = OhmIntelligence(
                local: { _, _ in
                    OhmFoundationModelsAskBackend(
                        isPrivateSpace: { $0.map(isPrivateSpace) ?? false },
                        readPageText: { await mobileAsk.read?($0) },
                        browserAccess: { mobileAsk.access?($0) }
                    )
                },
                hosting: { _, _ in nil })
            intelligence.deviceLink.bridge.attachedTabs = { await mobileAsk.attachedTabs?($0) ?? [] }
            intelligence.ask.localHostIdentity =
                UIDevice.current.userInterfaceIdiom == .pad
                ? (String(localized: "This iPad"), "ipad")
                : (String(localized: "This iPhone"), "iphone")
            intelligence.ask.isPrivateSpace = isPrivateSpace
            intelligence.ask.isSpaceLocked = { [weak core, weak spaceAccess] spaceID in
                guard let core, let spaceAccess else { return true }
                // A Space that is gone locks nothing, so its chats go on.
                return core.state.space(spaceID).map(spaceAccess.isLocked) ?? false
            }
            if let core, let spaceAccess {
                intelligence.ask.sites = OrbitAskSites(core: core, isLocked: spaceAccess.isLocked)
            }
            intelligence.ask.spaceIDForTab = { [weak core] tabID in
                core?.state.spaceID(forTab: tabID)
            }
            intelligence.ask.homeSpaceID = { [weak core] spaceID in
                core.flatMap { core in
                    spaceID.flatMap { core.state.space($0) }?.id
                        ?? core.state.workspaces.values.first { $0.kind == .persistent }?.defaultSpaceID
                }
            }
            if let core { intelligence.deviceLink.attachSync(core: core) }
            return intelligence
        }
        self.ohm = ohm
        let webKit = WebKitEngineBinding(keepsProfilesInMemory: usesIsolatedLaunch, runsExtensions: true)
        core.engines.register(webKit, isDefault: true)
        BrowserDeviceAppearanceStore.shared.adopt(into: core, environment: launchEnvironment)
        let legacyDevice = BrowserLegacyDeviceDefaults.read(for: launchEnvironment)
        BrowserLinkPreferenceStore.adopt(legacyDevice.linkPreferences, into: core)
        _ = try? core.send(legacyDevice.preferences)
        BrowserDefaultPageZoomStore.configure(core: core)
        let browser = try BrowserStore.production(core: core, launchEnvironment: launchEnvironment)
        browser.family.spaceWent = { [weak ohm] in
            guard OhmAIFeatures.shared.isEnabled else { return }
            ohm?.activate().ask.spaceWent($0, to: $1)
        }
        BrowserSearchCatalog.restore(into: core)
        BrowserAppPreferenceStore.shared.bind(
            to: browser, legacy: LegacyAppPreferences.read(for: launchEnvironment))
        let cloudSync =
            usesIsolatedLaunch
            ? BrowserCloudSyncController.isolated(core: core)
            : BrowserCloudSyncController(core: core)
        let sync = BrowserSync(core: core, cloud: cloudSync, ohm: ohm)
        core.syncJournalChangeHandler = { [weak sync] in
            Task { @MainActor in sync?.localChangesDidStage() }
        }
        let permissionCenter = BrowserSitePermissionCenter(core: core)
        permissionCenter.adoptLegacyRecords(legacyDevice.sitePermissions)
        let tabStateArchive = BrowserTabStateArchive.forLaunch(launchEnvironment)
        let mediaSessions = BrowserMediaSessionStore()
        if launchEnvironment.presentsShowcaseSession, let profileID = browser.shownSpace?.profileID {
            core.addShowcaseDownloads(profileID: profileID)
        }
        let downloads = MobileBrowserDownloads(core: core, permissionCenter: permissionCenter)
        BrowserPlatformDownloadPreferences.configure(core: core)
        downloadNotices = BrowserDownloadNotices(core: core, access: spaceAccess)
        let privateDownloads = MobileBrowserDownloads(
            core: core,
            workspaceKind: .private,
            permissionCenter: permissionCenter
        )
        let pages = MobileBrowserPageStore(
            browser: browser, usesEphemeralWebsiteDataStores: usesIsolatedLaunch, permissionCenter: permissionCenter,
            mediaSessionStore: mediaSessions, downloads: downloads, tabStateArchive: tabStateArchive,
            linkDestinationHost: BrowserLinkDestinationHost(browser: browser, spaceAccess: spaceAccess),
            transientBrowsing: BrowserTransientBrowsingCoordinator())

        self.browser = browser
        self.sync = sync
        agentRuns = MobileAgentRuns(
            ohm: ohm, isIsolated: usesIsolatedLaunch, usesCloud: { [weak cloudSync] in cloudSync?.isEnabled == true },
            requiresUnlocking: { [weak core] spaceID in
                core?.state.space(spaceID)?.settings.requiresAuthentication ?? false
            })
        filterLists = BrowserFilterListUpdater(core: core)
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
            || (usesIsolatedLaunch && !forcesOnboarding)
        _ = try? core.send(AdoptSetupCompletion(completed: !forcesOnboarding && alreadyCompleted))
        BrowserReleasePage.noteLaunch(in: core, environment: launchEnvironment)
        self.pages = pages
        self.spaceAccess = spaceAccess
        downloadNotices.open = { [weak pages] download in pages?.openDownload(download.id, in: .quickLook) }
        let vault = OhmAgentVaultController(isolated: usesIsolatedLaunch, locks: core.credentialLocks)
        vault.spaceLockChecker = { [weak browser, weak spaceAccess] spaceID in
            guard let browser, let spaceAccess, let space = browser.spaceModel(spaceID) else { return true }
            return spaceAccess.isLocked(space)
        }
        OhmAgentVaultController.active = vault
        self.vault = vault
        savedSignIns = SavedSignInWatch(
            vault: browser.credentialVault, passkeys: vault.passkeyStore,
            locks: { [weak core] in core?.spaceLocks ?? [:] })
        if !usesIsolatedLaunch {
            savedSignIns.start(
                came: UIApplication.didBecomeActiveNotification, left: UIApplication.didEnterBackgroundNotification)
        }
        Task { [vault, vaultStore = browser.credentialVault, spaces = browser.spaceModels.map(\.id)] in
            await vault.adoptSpacePolicies(of: vaultStore, spaces: spaces)
        }
        shortcuts = BrowserShortcutStore(core: core, legacyOverrides: legacyDevice.shortcuts)
        self.permissionCenter = permissionCenter
        let pageStoreRegistry = MobileBrowserPageStoreRegistry(primary: pages)
        self.pageStoreRegistry = pageStoreRegistry
        mobileAsk.read = { [weak core, weak spaceAccess, weak pageStoreRegistry] page in
            guard let core, let spaceAccess, let pageStoreRegistry, let tabID = page.tabID,
                let spaceID = page.spaceID ?? core.state.spaceID(forTab: tabID)
            else { return nil }
            return await Self.pageText(
                ofTab: tabID, in: spaceID, core: core, spaceAccess: spaceAccess, windows: pageStoreRegistry)
        }
        mobileAsk.access = { [weak core, weak spaceAccess, weak pageStoreRegistry, weak ohm] request in
            guard let core, let spaceAccess, let pageStoreRegistry, let ohm else { return nil }
            return Self.browserAccess(
                for: request, core: core, spaceAccess: spaceAccess, windows: pageStoreRegistry, ohm: ohm)
        }
        mobileAsk.attachedTabs = { [weak core, weak spaceAccess, weak pageStoreRegistry, weak vault] page in
            guard let core, let spaceAccess, let pageStoreRegistry, let vault else { return [] }
            return await Self.attachedTabs(
                of: page, core: core, spaceAccess: spaceAccess, windows: pageStoreRegistry, vault: vault)
        }
        let openWindows: @MainActor () -> [MobileBrowserPageStore] = { [weak pageStoreRegistry] in
            pageStoreRegistry?.normalStores ?? []
        }
        let extensionStore = WebKitExtensionStore(
            binding: webKit,
            folder: usesIsolatedLaunch
                ? nil
                : try? BrowserStore.sessionDirectory(for: launchEnvironment)?.deletingLastPathComponent()
                    .appendingPathComponent("Extensions", isDirectory: true),
            windows: openWindows,
            isLocked: { [weak spaceAccess] in spaceAccess?.isLocked($0) ?? true })
        webKit.extensions = extensionStore
        core.engines.extensions = BrowserExtensions(places: [extensionStore], core: core, windows: openWindows)
        self.mediaSessions = mediaSessions
        self.downloads = downloads
        self.privateDownloads = privateDownloads
        self.tabStateArchive = tabStateArchive
        if usesIsolatedLaunch {
            windowLayouts = BrowserWindowLayouts(
                defaults: launchEnvironment.persistentIsolationID.flatMap {
                    UserDefaults(suiteName: BrowserLaunchEnvironment.isolatedDefaultsSuiteName(isolationID: $0))
                })
        } else {
            windowLayouts = BrowserWindowLayouts(defaults: .standard)
        }
        windowLayouts.adoptLegacyRecords(into: core)
        browser.sweepAtLaunch()
        startupBehavior = browser.startupBehavior(for: launchEnvironment)
        let memoryPressure = BrowserMemoryPressureMonitor(core: core) { [pageStoreRegistry] in
            pageStoreRegistry.liveStores
        }
        if !usesIsolatedLaunch { memoryPressure.start() }
        self.memoryPressure = memoryPressure
        usesEphemeralWebsiteDataStores = usesIsolatedLaunch
        memoryPressure.ohmIntelligence = { [ohm] in ohm.intelligence }
    }

    // MARK: - Actions - On-Device Ask

    /// Space `id`, unless it is private, locked or gone.
    private static func openSpace(
        _ id: UUID, core: OhmKernel, spaceAccess: BrowserSpaceAccessController
    ) -> SpaceModel? {
        core.state.workspaces.values.lazy.filter { !$0.kind.isPrivate }.compactMap { $0.spaces.model(id) }.first
            .flatMap { spaceAccess.isLocked($0) ? nil : $0 }
    }

    private static let attachedExcerptTimeout: Duration = .seconds(3)

    /// The open web tabs `page` names, for a chat on a linked Mac, with what the loaded ones say now (including captions).
    /// Tabs of Private and locked Spaces stay out, also when their Space locks while they are read.
    private static func attachedTabs(
        of page: BrowserAskPageContext, core: OhmKernel, spaceAccess: BrowserSpaceAccessController,
        windows: MobileBrowserPageStoreRegistry, vault: OhmAgentVaultController
    ) async -> [RemoteChatAttachedTab] {
        var ids: [UUID] = []
        for id in [page.tabID].compactMap(\.self) + page.tabs.map(\.id) where !ids.contains(id) { ids.append(id) }
        var tabs: [RemoteChatAttachedTab] = []
        let deadline = ContinuousClock.now + attachedExcerptTimeout
        for id in ids.prefix(RemoteChatAttachedTab.maxTabs) {
            guard let offered = offeredTab(id, core: core, spaceAccess: spaceAccess) else { continue }
            let remaining = deadline - ContinuousClock.now
            let excerpt: String? =
                remaining > .zero
                ? await attachedTabExcerpt(
                    ofTab: id, in: offered.spaceID, timeout: remaining, windows: windows, vault: vault)
                : nil
            guard let still = offeredTab(id, core: core, spaceAccess: spaceAccess) else { continue }
            let isSame = still.url == offered.url
            if let tab = RemoteChatAttachedTab(
                tabID: id, url: still.url, title: still.title, excerpt: isSame ? excerpt : nil)
            {
                tabs.append(tab)
            }
        }
        return RemoteChatAttachedTab.bounded(
            tabs.filter { offeredTab($0.tabID, core: core, spaceAccess: spaceAccess) != nil })
    }

    private static func offeredTab(
        _ id: UUID, core: OhmKernel, spaceAccess: BrowserSpaceAccessController
    ) -> (spaceID: UUID, url: String, title: String)? {
        for workspace in core.state.workspaces.values {
            for space in workspace.spaces.models {
                guard let tab = space.tabs.model(id) else { continue }
                let webURL = tab.url.flatMap(URL.init(string:)).flatMap { $0.webScheme != nil ? $0 : nil }
                let copied = webURL.flatMap { core.linkToCopy($0, title: tab.displayTitle).url }
                let isWeb = tab.nativeView == nil && tab.surface.showsPage && !tab.isStartPage && webURL != nil
                guard let copied,
                    AttachedTabGate().offers(
                        isWeb: isWeb, known: workspace.kind.keepsAppPreferences,
                        privateSpace: workspace.kind.isPrivate, locked: spaceAccess.isLocked(space))
                else { return nil }
                return (space.id, copied.absoluteString, tab.displayTitle)
            }
        }
        return nil
    }

    private static func residentWebPage(
        ofTab tabID: UUID, in spaceID: UUID, windows: MobileBrowserPageStoreRegistry
    ) -> MobileBrowserPage? {
        guard let resident = windows.normalStores.lazy.compactMap({ $0.residentPage(ofTab: tabID) }).first,
            resident.spaceID == spaceID, resident.webView.url?.webScheme != nil
        else { return nil }
        return resident
    }

    /// What the loaded page of tab `id` says now (text plus media transcript when present), redacted and bounded in time.
    private static func attachedTabExcerpt(
        ofTab tabID: UUID, in spaceID: UUID, timeout: Duration,
        windows: MobileBrowserPageStoreRegistry, vault: OhmAgentVaultController
    ) async -> String? {
        guard let resident = residentWebPage(ofTab: tabID, in: spaceID, windows: windows),
            let startURL = resident.webView.url
        else { return nil }
        let probe = resident.handoffProbe
        let readTask = Task { @MainActor in
            await probe.attachedExcerpt(maxChars: RemoteChatAttachedTab.maxExcerptBytes)
        }
        let timer = Task {
            try? await Task.sleep(for: timeout)
            readTask.cancel()
        }
        let raw = await readTask.value
        timer.cancel()
        guard let raw, !raw.isEmpty, resident.webView.url == startURL else { return nil }
        return MemoryRiskScanner.scrubSecrets(
            SecretRedactor.redact(raw, knownSecrets: vault.recentSecrets(forTab: tabID))
        ).scrubbed
    }

    /// The text of a tab some window has loaded.
    private static func pageText(
        ofTab tabID: UUID, in spaceID: UUID, core: OhmKernel, spaceAccess: BrowserSpaceAccessController,
        windows: MobileBrowserPageStoreRegistry
    ) async -> String? {
        let isOpen = { openSpace(spaceID, core: core, spaceAccess: spaceAccess) != nil }
        guard isOpen(), let resident = residentWebPage(ofTab: tabID, in: spaceID, windows: windows) else { return nil }
        if let probed = await resident.handoffProbe.attachedExcerpt(maxChars: 6_000), isOpen() {
            return probed
        }
        let script = "(document.body ? document.body.innerText : '').slice(0, 6000)"
        guard let raw = try? await resident.webView.evaluateJavaScript(script) as? String, isOpen() else {
            return nil
        }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// What the on-device model may see and use for `request`: the Space its chat is in, and no other.
    private static func browserAccess(
        for request: BrowserAskTurnRequest, core: OhmKernel, spaceAccess: BrowserSpaceAccessController,
        windows: MobileBrowserPageStoreRegistry, ohm: OhmIntelligenceHost
    ) -> OhmFoundationModelsAskBackend.BrowserAccess? {
        guard let spaceID = request.spaceID ?? request.page?.spaceID else { return nil }
        let space = { openSpace(spaceID, core: core, spaceAccess: spaceAccess) }
        let window = { windows.normalStores.first { $0.browser.shownSpace?.id == spaceID }?.browser }
        let tabs = { () -> [TabStateModel] in
            guard let space = space(), let ask = ohm.intelligence?.ask else { return [] }
            let takenOut = ask.takenOut(of: request.threadID).tabIDs
            let own = Set(space.tabs.models.map(\.id))
            return (space.shownPins.filter { !own.contains($0.id) } + space.tabs.models).filter {
                $0.nativeView == nil && $0.placement.isPersons && !takenOut.contains($0.id)
            }
        }
        return .init(
            isOpen: { OhmAIFeatures.shared.isEnabled && space() != nil },
            trustDial: { ohm.intelligence?.ask.dial(of: request.threadID) ?? .look },
            tabs: {
                let active = window()?.selectedTabID(in: spaceID)
                return tabs().map {
                    .init(
                        tabID: $0.id, title: $0.displayTitle, address: $0.url ?? "", isActive: $0.id == active,
                        isPinned: $0.placement == .pinned)
                }
            },
            history: { query in
                let words = AskSessionStore.searchKeywords(for: query)
                return (space()?.groupHistory ?? []).lazy.filter { entry in
                    let text = (entry.title + " " + entry.url).lowercased()
                    return URL(string: entry.url)?.webScheme != nil && words.contains { text.contains($0) }
                }.prefix(8).map { .init(title: SecretRedactor.redact($0.title), address: $0.url) }
            },
            readTab: { tabID in
                guard let tab = tabs().first(where: { $0.id == tabID }) else { return nil }
                // A pinned tab a Sub-Space shares belongs to the Space that holds it.
                return await pageText(
                    ofTab: tabID, in: core.state.spaceID(forTab: tab.id) ?? spaceID, core: core,
                    spaceAccess: spaceAccess, windows: windows)
            },
            openTab: { url in
                guard space() != nil,
                    let store = windows.normalStores.first(where: { $0.browser.shownSpace?.id == spaceID })
                else { return false }
                return store.openFromAsk(url)
            })
    }

    // MARK: - Actions - Following

    /// Triggers iOS Tailscale VPN On Demand when paired Macs have MagicDNS routes.
    func warmTailscaleIfNeeded() {
        guard let deviceLink = ohm.intelligence?.deviceLink, !deviceLink.pairedMacs.isEmpty else { return }
        deviceLink.bridge.warmTailscaleOnDemand()
    }

    /// Resets the warm-probe throttle when backgrounding so returning to Ohm always triggers On Demand.
    func resetTailscaleWarmThrottle() {
        ohm.intelligence?.deviceLink.bridge.resetTailscaleWarmThrottle()
    }

    /// Follows the chats of `macs`, and no longer those of any other.
    func follow(_ macs: [UUID]) {
        following?.cancel()
        guard OhmAIFeatures.shared.isEnabled, !macs.isEmpty else {
            following = nil
            return
        }
        warmTailscaleIfNeeded()
        agentRuns.attachNotifications()
        following = Task { [ohm] in await ohm.intelligence?.ask.followMacs(macs) }
    }

    func windowContent(id windowID: UUID) -> some View {
        MobileBrowserWindowScene(
            id: windowID,
            rootBrowser: browser,
            permissionCenter: permissionCenter,
            pageStoreRegistry: pageStoreRegistry,
            spaceAccess: spaceAccess,
            tabStateArchive: tabStateArchive,
            windowLayouts: windowLayouts,
            startupBehavior: startupBehavior,
            memoryPressure: memoryPressure,
            usesEphemeralWebsiteDataStores: usesEphemeralWebsiteDataStores,
            mediaSessions: mediaSessions,
            downloads: downloads,
            privateDownloads: privateDownloads
        )
        .environment(sync)
        .environment(vault)
        .environment(ohm)
        .onContinueUserActivity("ASCredentialExchangeActivity") { activity in
            if #available(iOS 26.0, *),
                let token = OhmVaultCXFImporter.importToken(from: activity)
            {
                Task {
                    await self.vault.imports.receive(token: token, browser: self.browser)
                }
            }
        }
        .environment(\.filterListUpdater, filterLists)
        .browserSetupOverlay(browser: browser, sync: sync, ohm: ohm)
        .onChange(of: OhmAIFeatures.shared.isEnabled) { _, isEnabled in
            if isEnabled {
                self.ohm.activateIfLinked()
                self.agentRuns.attachNotifications()
                let macIDs = self.ohm.intelligence?.deviceLink.pairedMacs.map(\.id) ?? []
                if !macIDs.isEmpty { self.follow(macIDs) }
            } else {
                self.following?.cancel()
                self.following = nil
                Task { @MainActor in await self.ohm.suspendForAIDisabled() }
            }
        }
        .task {
            self.browser.family.configureSpaceDataCleanup(self.pageStoreRegistry, from: self.browser)
            self.filterLists.start()
            self.ohm.activateIfLinked()
            self.warmTailscaleIfNeeded()
            if self.browser.core.state.setupCompleted != false {
                guard (try? await Task.sleep(for: BrowserCloudSyncController.launchDelay)) != nil else { return }
            }
            await self.sync.start()
        }
    }
}
