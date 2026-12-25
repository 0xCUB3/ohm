import Foundation
import Observation

@Observable
@MainActor
final class MobileBrowserWindowSceneModel {
    // MARK: - Types

    /// A window's private browsing: a private workspace of its own and what
    /// shows it. It closes with the window.
    struct PrivateBrowsingRuntime {
        let browser: BrowserStore
        let pages: MobileBrowserPageStore
        let transientBrowsing: BrowserTransientBrowsingCoordinator
    }

    // MARK: - Variables

    let browser: BrowserStore
    let pages: MobileBrowserPageStore
    let transientBrowsing: BrowserTransientBrowsingCoordinator
    /// This window's private browsing. A window shown again after it closed
    /// browses in a new private workspace, never in the one that closed.
    private(set) var privateRuntime: PrivateBrowsingRuntime
    let windowState: BrowserWindowStateStore
    let pageStoreRegistry: MobileBrowserPageStoreRegistry
    let spaceAccess: BrowserSpaceAccessController
    let startupBehavior: StartupBehavior
    /// The pages both of the window's workspaces picture, which stay while it goes from one to the other.
    let tabPictures = MobileTabPictures()

    @ObservationIgnored private let privateDownloads: MobileBrowserDownloads?
    /// Whether the window closed, taking its private workspace with it.
    @ObservationIgnored private var isClosed = false

    var privateBrowser: BrowserStore { privateRuntime.browser }
    var privatePages: MobileBrowserPageStore { privateRuntime.pages }
    var privateTransientBrowsing: BrowserTransientBrowsingCoordinator { privateRuntime.transientBrowsing }

    // MARK: - Initializers

    init(
        id: UUID,
        rootBrowser: BrowserStore,
        permissionCenter: BrowserSitePermissionCenter,
        pageStoreRegistry: MobileBrowserPageStoreRegistry,
        spaceAccess: BrowserSpaceAccessController,
        tabStateArchive: (any BrowserTabStateArchiving)?,
        windowLayouts: BrowserWindowLayouts,
        startupBehavior: StartupBehavior,
        usesEphemeralWebsiteDataStores: Bool = false,
        mediaSessionStore: BrowserMediaSessionStore? = nil,
        downloads: MobileBrowserDownloads? = nil,
        privateDownloads: MobileBrowserDownloads? = nil
    ) {
        // A scene restores the Space it showed, and its tab only where the person starts with it.
        let browser = rootBrowser.makeWindowStore(
            BrowserWindowOpening(id: id, saved: true, restoresTabs: startupBehavior.activatesRestoredTab))
        let windowState = BrowserWindowStateStore(id: id, browser: browser, layouts: windowLayouts)
        let transientBrowsing = BrowserTransientBrowsingCoordinator()
        let pages = MobileBrowserPageStore(
            browser: browser, usesEphemeralWebsiteDataStores: usesEphemeralWebsiteDataStores,
            permissionCenter: permissionCenter, mediaSessionStore: mediaSessionStore, downloads: downloads,
            tabStateArchive: tabStateArchive,
            linkDestinationHost: BrowserLinkDestinationHost(browser: browser, spaceAccess: spaceAccess),
            transientBrowsing: transientBrowsing)
        browser.tabCopying = pages
        self.browser = browser
        self.pages = pages
        self.transientBrowsing = transientBrowsing
        privateRuntime = Self.openPrivateBrowsing(
            core: rootBrowser.core, spaceAccess: spaceAccess, downloads: privateDownloads)
        self.privateDownloads = privateDownloads
        self.windowState = windowState
        self.pageStoreRegistry = pageStoreRegistry
        self.spaceAccess = spaceAccess
        self.startupBehavior = startupBehavior
    }

    // MARK: - Actions - Window

    func activateWindow() {
        reopenIfClosed()
        pageStoreRegistry.register(pages)
        pageStoreRegistry.registerPrivateBrowsing(privatePages)
    }

    func cleanupDeferredWebsiteDataStores() async {
        await BrowserDeferredWebsiteDataStoreCleanup.cleanupPendingStores()
    }

    func sweepExpiredTabsWhileActive() async {
        await browser.sweepExpiredBrowsingDataWhileSceneIsActive()
    }

    func prepareForInactiveScene() {
        spaceAccess.lockAll(sceneWentInactive: true)
        forgetLockedPictures()
        flushPendingPersistence()
    }

    func prepareForBackgroundScene() {
        spaceAccess.lockAll()
        forgetLockedPictures()
        flushPendingPersistence()
    }

    /// Private Browsing doesn't follow the window's Spaces, so what locks behind it is forgotten here.
    private func forgetLockedPictures() {
        tabPictures.forget(spaces: Set(browser.spaceModels.filter(spaceAccess.isLocked).map(\.id)))
    }

    /// The window closed. Other windows still present the standard
    /// confirmations they share; this window's private workspace closes with
    /// it, and so do its private downloads and their records in the shared
    /// private center. Closing it again does nothing.
    func closeWindowRuntime() {
        guard !isClosed else { return }
        isClosed = true
        closePrivateWorkspace()
        pageStoreRegistry.unregister(pages)
        pageStoreRegistry.unregister(privatePages)
        flushPendingPersistence()
    }

    func togglePrivateBrowsing(from mode: WorkspaceKind) -> WorkspaceKind {
        if mode.isPrivate {
            cancelPrivateDownloadConfirmations()
            return .persistent
        }
        return .private
    }

    /// Opens `url` as a new tab in private browsing, switching to it.
    func openInPrivateBrowsing(_ url: URL, from mode: WorkspaceKind) -> WorkspaceKind {
        let destination = mode.isPrivate ? mode : togglePrivateBrowsing(from: mode)
        if let space = privateBrowser.shownSpace ?? privateBrowser.spaceModels.first,
            privateBrowser.openNewTab(url: url, matching: BrowserSpaceRuntimeAssignment(space: space)) != nil
        {
            privatePages.selectAndNavigate(to: url.absoluteString)
        }
        return destination
    }

    /// Opens a link another app handed this window where the core routes it,
    /// which is never a locked Space.
    @discardableResult
    func routeExternalURL(_ url: URL) async -> Bool {
        guard ExternalWebLink.accepts(url),
            let placement = try? browser.core.query(
                RouteExternalLink(windowIDs: [browser.windowID], url: url.absoluteString)),
            let spaceID = placement.spaceID,
            let space = browser.spaceModel(spaceID),
            await spaceAccess.unlock(space)
        else { return false }
        let assignment = BrowserSpaceRuntimeAssignment(space: space)
        guard browser.spaceModel(matching: assignment) != nil else { return false }
        if placement.opensQuickWindow {
            transientBrowsing.presentQuickWindow(BrowserQuickWindowRequest(url: url, spaceAssignment: assignment))
            return true
        }
        guard browser.openNewTab(url: url, matching: assignment) != nil else { return false }
        pages.selectAndNavigate(to: url.absoluteString)
        return true
    }

    // MARK: - Actions - Private browsing

    /// A new private workspace in `core` and what shows it in this window.
    private static func openPrivateBrowsing(
        core: OhmKernel, spaceAccess: BrowserSpaceAccessController, downloads: MobileBrowserDownloads?
    ) -> PrivateBrowsingRuntime {
        let privateBrowser = BrowserStore.privateBrowsing(core: core)
        let privateTransientBrowsing = BrowserTransientBrowsingCoordinator()
        let privatePages = MobileBrowserPageStore(
            browser: privateBrowser,
            workspaceKind: .private,
            permissionCenter: downloads?.center.permissionCenter ?? BrowserSitePermissionCenter(),
            downloads: downloads,
            linkDestinationHost: BrowserLinkDestinationHost(browser: privateBrowser, spaceAccess: spaceAccess),
            transientBrowsing: privateTransientBrowsing)

        privateBrowser.tabCopying = privatePages
        return PrivateBrowsingRuntime(
            browser: privateBrowser, pages: privatePages, transientBrowsing: privateTransientBrowsing)
    }

    /// Closes this window's private workspace, once: its pages, downloads and
    /// their records go with it.
    private func closePrivateWorkspace() {
        cancelPrivateDownloadConfirmations()
        tabPictures.forget(spaces: Set(privateBrowser.spaceModels.map(\.id)))
        for space in privateBrowser.spaceModels {
            privatePages.downloadCenter.deleteRecords(profileID: space.profileID, spaceID: space.id)
        }
        privateBrowser.close()
        privateBrowser.family.close()
    }

    /// A window shown again after it closed browses privately in a new
    /// workspace.
    private func reopenIfClosed() {
        guard isClosed else { return }
        isClosed = false
        privateRuntime = Self.openPrivateBrowsing(
            core: browser.core, spaceAccess: spaceAccess, downloads: privateDownloads)
    }

    /// Private downloads share one confirmation across windows; this window
    /// cancels only its own private profile's requests.
    private func cancelPrivateDownloadConfirmations() {
        privatePages.downloadRiskConfirmation.cancelAll(
            profileIDs: Set(privateBrowser.spaceModels.map(\.profileID)))
    }

    private func flushPendingPersistence() {
        // Reading resident WebKit session state must happen while pages remain
        // resident, before the asynchronous persistence flush begins.
        pages.archiveResidentTabStates()
        // iOS may suspend the app once the scene leaves the foreground and end
        // it while suspended, so the flush keeps it running until it is done.
        let backgroundTask = MobileBackgroundTask(named: "Save pending edits")
        Task { [browser, pages] in
            await BrowserPersistenceFlush().run {
                await browser.flushPendingSyncPersistenceUntilSettled()
                await pages.flushPendingTabStateWrites()
                await browser.core.engines.flushPersistentData()
            }
            backgroundTask.end()
        }
    }
}
