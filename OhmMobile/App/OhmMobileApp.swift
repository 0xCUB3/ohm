import AuthenticationServices
import OhmCore
import SwiftUI

@main
struct OhmMobileApp: App {
    @State private var launch = BrowserApplicationLaunch { try BrowserMobileApplication() }

    var body: some Scene {
        WindowGroup(for: MobileWindowRequest.self) { $request in
            Group {
                if let application = launch.value, application.presentsInstalledApplicationUI {
                    application.windowContent(id: request.id)
                } else if launch.failure != nil {
                    VStack(spacing: 12) {
                        Text("Ohm couldn’t open your session.")
                            .font(.headline)
                        if let message = launch.failure?.localizedDescription {
                            Text(message)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                        }
                        Button("Try Again") { launch.retry() }
                    }
                    .padding()
                } else {
                    EmptyView()
                }
            }
        } defaultValue: {
            MobileWindowRequest()
        }
        .commands {
            if let application = launch.value {
                MobileBrowserCommands(shortcuts: application.shortcuts)
            }
        }
    }
}

@MainActor
private final class BrowserMobileApplication {
    let browser: BrowserStore
    let cloudSync: BrowserCloudSyncController
    let filterLists: BrowserFilterListUpdater
    let pages: MobileBrowserPageStore
    let spaceAccess: BrowserSpaceAccessController
    let passkeyAccess: BrowserPasskeyAccessController
    let vault: OhmAgentVaultController
    let shortcuts: BrowserShortcutStore
    let permissionCenter: BrowserSitePermissionCenter
    let pageStoreRegistry: MobileBrowserPageStoreRegistry
    let mediaSessions: BrowserMediaSessionStore
    let ohm: OhmIntelligenceHost
    let downloads: MobileBrowserDownloads
    let privateDownloads: MobileBrowserDownloads
    let downloadNotices: BrowserDownloadNotices
    let tabStateArchive: (any BrowserTabStateArchiving)?
    let windowLayouts: BrowserWindowLayouts
    let startupBehavior: StartupBehavior
    let usesEphemeralWebsiteDataStores: Bool
    let presentsInstalledApplicationUI: Bool
    let memoryPressure: BrowserMemoryPressureMonitor

    init() throws {
        #if OHM_REVIEW_BUILD
            BrowserLaunchEnvironment.applyReviewBuildDefaults(persistenceID: "core-native-ui-review")
        #endif
        let launchEnvironment = BrowserLaunchEnvironment.current
        let usesIsolatedLaunch = launchEnvironment.requiresIsolation
        BrowserAutomaticQuoteSubstitutionPreference.registerDefault()
        presentsInstalledApplicationUI = launchEnvironment.presentsInstalledApplicationUI
        let core = try BrowserStore.launchCore(for: launchEnvironment)
        let spaceAccess = BrowserSpaceAccessController()
        let ohm = OhmIntelligenceHost { [weak core, weak spaceAccess] in
            let intelligence = OhmIntelligence(local: { _, _ in nil }, hosting: { _, _ in nil })
            intelligence.ask.isSpaceLocked = { [weak core, weak spaceAccess] spaceID in
                guard let core, let spaceAccess else { return true }
                for workspace in core.state.workspaces.values {
                    if let space = workspace.spaces.model(spaceID) {
                        return spaceAccess.isLocked(space)
                    }
                }
                return true
            }
            intelligence.ask.spaceIDForTab = { [weak core] tabID in
                core?.state.spaceID(forTab: tabID)
            }
            if let core, let spaceAccess {
                intelligence.deviceLink.attachPeerSync(core: core, spaceAccess: spaceAccess)
            }
            return intelligence
        }
        self.ohm = ohm
        core.engines.register(WebKitEngineBinding(keepsProfilesInMemory: usesIsolatedLaunch), isDefault: true)
        BrowserDeviceAppearanceStore.shared.adopt(into: core, environment: launchEnvironment)
        let legacyDevice = BrowserLegacyDeviceDefaults.read(for: launchEnvironment)
        BrowserLinkPreferenceStore.adopt(legacyDevice.linkPreferences, into: core)
        _ = try? core.send(legacyDevice.preferences)
        BrowserDefaultPageZoomStore.configure(core: core)
        let browser = try BrowserStore.production(core: core, launchEnvironment: launchEnvironment)
        BrowserSearchCatalog.restore(into: core)
        BrowserAppPreferenceStore.shared.bind(
            to: browser, legacy: LegacyAppPreferences.read(for: launchEnvironment))
        let transientBrowsing = BrowserTransientBrowsingCoordinator()
        let cloudSync =
            usesIsolatedLaunch
            ? BrowserCloudSyncController.isolated(core: core)
            : BrowserCloudSyncController(core: core)
        core.syncJournalChangeHandler = { [weak cloudSync, weak ohm] in
            Task { await cloudSync?.localChangesDidStage() }
            Task { @MainActor [weak ohm] in
                ohm?.intelligence?.deviceLink.localChangesDidStage()
            }
        }
        browser.attachSpaceAccess(spaceAccess)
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
            window: browser, usesEphemeralWebsiteDataStores: usesIsolatedLaunch,
            permissionCenter: permissionCenter,
            mediaSessionStore: mediaSessions, downloads: downloads, tabStateArchive: tabStateArchive,
            spaceAccess: spaceAccess, transientBrowsing: transientBrowsing)

        self.browser = browser
        self.cloudSync = cloudSync
        filterLists = BrowserFilterListUpdater(core: core)
        _ = try? core.send(AdoptSetupCompletion(completed: true))
        BrowserReleasePage.noteLaunch(in: core, environment: launchEnvironment)
        self.pages = pages
        self.spaceAccess = spaceAccess
        downloadNotices.open = { [weak pages] download in pages?.openDownload(download.id, in: .quickLook) }
        passkeyAccess = BrowserPasskeyAccessController(core: core)
        let vault = OhmAgentVaultController(isolated: usesIsolatedLaunch)
        vault.spaceLockChecker = { [weak browser, weak spaceAccess] spaceID in
            guard let browser, let spaceAccess, let space = browser.spaceModel(spaceID) else { return true }
            return spaceAccess.isLocked(space)
        }
        OhmAgentVaultController.active = vault
        self.vault = vault
        browser.attachAgentVault(vault)
        shortcuts = BrowserShortcutStore(core: core, legacyOverrides: legacyDevice.shortcuts)
        self.permissionCenter = permissionCenter
        let pageStoreRegistry = MobileBrowserPageStoreRegistry(primary: pages)
        self.pageStoreRegistry = pageStoreRegistry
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
        .environment(cloudSync)
        .environment(passkeyAccess)
        .environment(vault)
        .environment(ohm)
        .onContinueUserActivity("ASCredentialExchangeActivity") { activity in
            if #available(iOS 26.0, *),
                let token = OhmVaultCXFImporter.importToken(from: activity),
                let spaceID = self.browser.shownSpace?.id
            {
                Task {
                    await self.vault.receiveCredentialExchange(token: token, into: spaceID, browser: self.browser)
                }
            }
        }
        .environment(\.filterListUpdater, filterLists)
        .task {
            self.browser.family.configureSpaceDataCleanup(self.pageStoreRegistry, from: self.browser)
            self.filterLists.start()
            guard (try? await Task.sleep(for: BrowserCloudSyncController.launchDelay)) != nil else { return }
            await self.cloudSync.start()
        }
    }
}
