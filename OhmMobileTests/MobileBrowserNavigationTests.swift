import SwiftUI
import UIKit
import WebKit
import XCTest

@testable import OhmMobile

@MainActor
final class MobileBrowserNavigationTests: XCTestCase {

    func testLockedCompactShellNeverAutomaticallyRestoresItsPage() async throws {
        var locked = makeSpace(index: 195)
        let tab = TabState.Seed(title: "Protected", url: URL(string: "about:blank"), placement: .current)
        locked.tabs = [tab]
        locked.settings.accessPolicy = .deviceOwnerAuthentication
        let browser = BrowserStore.hostingPages(
            SessionState.Seed(spaces: [locked]),
            showing: locked.id,
            tabs: shownTabs(in: [locked])
        )
        let pages = MobileBrowserPageStore(browser: browser, usesEphemeralWebsiteDataStores: true)
        let access = BrowserSpaceAccessController()
        browser.attachSpaceAccess(access)
        let navigation = MobileBrowserNavigationState()
        let model = MobileBrowserRootModel(
            browser: browser,
            pages: pages,
            navigation: navigation,
            spaceAccess: access,
            windowState: nil,
            startupBehavior: .lastActiveTab,
            persistedSidebarWidth: MobileBrowserRootLayout.defaultRegularSidebarWidth
        )
        let transientBrowsing = BrowserTransientBrowsingCoordinator()
        let shell = OrbitMobileShellView(
            model: model,
            dataDeleter: MobileBrowserPageStoreRegistry(primary: pages),
            transientBrowsing: transientBrowsing,
            suspendsCompactPagePresentation: false,
            holdsStartup: false,
            togglePrivateBrowsing: {},
            closePrivateBrowsing: {}
        )
        let window = mountBrowserSurface(safeAreaInsets: .zero, content: shell)
        defer {
            window.isHidden = true
            window.rootViewController = nil
        }

        try await waitUntil(timeout: .seconds(5)) { model.hasPreparedBrowser }
        XCTAssertNil(pages.activePage)
        XCTAssertFalse(pages.containsResidentPage(for: tab.id))
        XCTAssertNil(firstWebHostView(in: window))

        model.openAskTab()
        model.openNewTab()
        XCTAssertEqual(browser.shownTab?.id, tab.id)
        XCTAssertNil(pages.activePage)

        // The same mounted shell must still restore an authorized tab once
        // the person authenticates, and drop its web host view again on re-lock.
        browser.unlockForTesting(locked)
        try await waitUntil("unlocked page restored", timeout: .seconds(5)) { pages.activePage?.tabID == tab.id }
        try await waitUntil("web host mounted", timeout: .seconds(5)) {
            self.flushLayout(in: window)
            return self.firstWebHostView(in: window) != nil
        }

        access.lockAll()
        XCTAssertTrue(access.isLocked(try XCTUnwrap(browser.shownSpace)))
        try await waitUntil("active page cleared on re-lock", timeout: .seconds(5)) { pages.activePage == nil }
        try await waitUntil("web host removed on re-lock", timeout: .seconds(5)) {
            self.flushLayout(in: window)
            return self.firstWebHostView(in: window) == nil
        }
        XCTAssertNil(pages.activePage)
        XCTAssertTrue(pages.containsResidentPage(for: tab.id))
    }

    /// Unlocking a protected compact Space while `prepareBrowser()` is suspended
    /// must clear deferred page activation immediately so the selected tab
    /// activates once preparation finishes.
    func testUnlockingLockedCompactSpaceBeforePrepareCompletesActivatesSelectedTab() async throws {
        var locked = makeSpace(index: 196)
        let tab = TabState.Seed(
            id: UUID(fixed: 1969),
            title: "Protected",
            url: URL(string: "https://unlock-startup.ohm.test/"),
            placement: .current
        )
        locked.tabs = [tab]
        locked.settings.accessPolicy = .deviceOwnerAuthentication
        let contentRules = GatedMobileContentRuleListProvider()
        defer { contentRules.resume() }
        let browser = BrowserStore.hostingPages(
            SessionState.Seed(spaces: [locked]),
            showing: locked.id,
            tabs: shownTabs(in: [locked]),
            core: .hostingPages(contentRuleLists: contentRules)
        )
        let pages = MobileBrowserPageStore(browser: browser, usesEphemeralWebsiteDataStores: true)
        let access = BrowserSpaceAccessController()
        browser.attachSpaceAccess(access)
        let navigation = MobileBrowserNavigationState()
        let model = MobileBrowserRootModel(
            browser: browser,
            pages: pages,
            navigation: navigation,
            spaceAccess: access,
            windowState: nil,
            startupBehavior: .lastActiveTab,
            persistedSidebarWidth: MobileBrowserRootLayout.defaultRegularSidebarWidth
        )

        model.presentationChanged(to: .compact)
        let lockedSnapshot = model.lockSnapshot(presentation: .compact)
        XCTAssertTrue(lockedSnapshot.isLocked)
        model.synchronizeLockTransition(from: lockedSnapshot, to: lockedSnapshot)
        XCTAssertTrue(navigation.defersPageActivation)

        let prepareTask = Task { await model.prepareBrowser() }
        try await waitUntil("content blocking started", timeout: .seconds(5)) { contentRules.didStart }
        XCTAssertFalse(model.hasPreparedBrowser)

        browser.unlockForTesting(locked)
        let unlockedSnapshot = model.lockSnapshot(presentation: .compact)
        XCTAssertFalse(unlockedSnapshot.isLocked)
        model.synchronizeLockTransition(from: lockedSnapshot, to: unlockedSnapshot)

        XCTAssertFalse(navigation.defersPageActivation)
        XCTAssertFalse(model.hasPreparedBrowser)
        XCTAssertNil(pages.activePage)

        contentRules.resume()
        _ = await prepareTask.value

        XCTAssertTrue(model.hasPreparedBrowser)
        XCTAssertFalse(navigation.defersPageActivation)
        XCTAssertEqual(pages.activePage?.tabID, tab.id)
    }

    /// A private window's website data lives only as long as private
    /// browsing does: ending it erases each private profile, so no later page
    /// of the profile finds the store its pages browsed in.
    func testEndingPrivateBrowsingDropsTheStoreItsPagesBrowsedIn() async throws {
        let browser = BrowserStore.privateBrowsing(core: .hostingPages())
        let pages = MobileBrowserPageStore(
            browser: browser,
            workspaceKind: .private,
            usesEphemeralWebsiteDataStores: true
        )
        pages.select()
        let privateStore = try XCTUnwrap(pages.activePage).webView.configuration.websiteDataStore

        pages.closePrivateBrowsingSession(browser.spaceModels.map(BrowserSpaceRuntimeAssignment.init(space:)))
        // The erasure runs once the private window's own teardown finished.
        try await Task.sleep(for: .milliseconds(100))
        pages.select()
        let laterStore = try XCTUnwrap(pages.activePage).webView.configuration.websiteDataStore

        XCTAssertFalse(laterStore.isPersistent)
        XCTAssertFalse(laterStore === privateStore)
        pages.closePrivateBrowsingSession(browser.spaceModels.map(BrowserSpaceRuntimeAssignment.init(space:)))
        browser.resetPrivateBrowsingSession()
    }

    func testDownloadConfirmationQueuesConcurrentRequestsWithoutChangingSpaceOwnership() async throws {
        let confirmation = MobileDownloadRiskConfirmationCoordinator()
        let firstAssessment = DownloadRiskAssessment(
            sanitizedFilename: "first.command",
            reasons: [.executableOrInstaller]
        )
        let secondAssessment = DownloadRiskAssessment(
            sanitizedFilename: "second.mobileconfig",
            reasons: [.executableOrInstaller, .dangerousTypeMismatch]
        )

        let firstApproval = Task {
            await confirmation.requestApproval(
                assessment: firstAssessment,
                sourceURL: URL(string: "https://first.ohm.test/file"),
                spaceName: "Work",
                profileID: UUID()
            )
        }
        try await waitUntil {
            confirmation.request?.assessment == firstAssessment
        }
        let secondApproval = Task {
            await confirmation.requestApproval(
                assessment: secondAssessment,
                sourceURL: URL(string: "https://second.ohm.test/file"),
                spaceName: "Private",
                profileID: UUID()
            )
        }
        await Task.yield()

        XCTAssertEqual(confirmation.request?.assessment, firstAssessment)
        XCTAssertEqual(confirmation.request?.spaceName, "Work")

        confirmation.approve()

        let firstWasApproved = await firstApproval.value
        XCTAssertTrue(firstWasApproved)
        try await waitUntil {
            confirmation.request?.assessment == secondAssessment
        }
        XCTAssertEqual(confirmation.request?.spaceName, "Private")

        confirmation.cancel()

        let secondWasApproved = await secondApproval.value
        XCTAssertFalse(secondWasApproved)
        XCTAssertNil(confirmation.request)
    }

    func testDismissingDownloadConfirmationFailsClosed() async throws {
        let confirmation = MobileDownloadRiskConfirmationCoordinator()
        let assessment = DownloadRiskAssessment(
            sanitizedFilename: "installer.pkg",
            reasons: [.executableOrInstaller]
        )
        let approval = Task {
            await confirmation.requestApproval(
                assessment: assessment,
                sourceURL: nil,
                spaceName: "Personal",
                profileID: UUID()
            )
        }
        try await waitUntil { confirmation.isPresented }

        confirmation.isPresented = false

        let wasApproved = await approval.value
        XCTAssertFalse(wasApproved)
        XCTAssertNil(confirmation.request)
    }

    // MARK: - Upward reveal routing

    func testDeletingSpaceThroughMobileRegistryReleasesEveryWindowBeforeSharedData() async throws {
        let space = makeSpace(index: 35)
        let tabID = try XCTUnwrap(space.tabs.first?.id)
        let remover = RecordingMobileWebsiteDataStoreRemover()
        let primaryBrowser = BrowserStore.hostingPages(
            SessionState.Seed(spaces: [space]), core: .hostingPages(profileStores: remover))
        let primaryPages = MobileBrowserPageStore(
            browser: primaryBrowser,
            usesEphemeralWebsiteDataStores: false
        )
        // Another window of the same workspace, which keeps pages of its own.
        let secondaryPages = MobileBrowserPageStore(
            browser: primaryBrowser.makeWindowStore(),
            usesEphemeralWebsiteDataStores: true
        )
        let registry = MobileBrowserPageStoreRegistry(primary: primaryPages)
        registry.register(secondaryPages)
        primaryPages.present(space: space.id)
        secondaryPages.present(space: space.id)
        XCTAssertFalse(
            try XCTUnwrap(
                primaryPages.activePage?.webView.configuration.websiteDataStore
            ).isPersistent
        )
        XCTAssertFalse(
            try XCTUnwrap(
                secondaryPages.activePage?.webView.configuration.websiteDataStore
            ).isPersistent
        )

        try await registry.deleteData(
            for: SpaceDeletionState(
                id: UUID(), spaceID: space.id, profileID: space.ownProfileID, erasedProfileIDs: [space.profileID],
                successorID: nil, erasing: [space.profileID]))

        XCTAssertFalse(primaryPages.containsResidentPage(for: tabID))
        XCTAssertFalse(secondaryPages.containsResidentPage(for: tabID))
        XCTAssertEqual(remover.removedProfileIDs, [space.profileID])
    }

    func testPageStoreMemoryPressureRespectsMobileWarningAndCriticalLimits() async throws {
        let tabs = (1...8).map { index in
            TabState.Seed(
                id: UUID(fixed: 460 + index),
                title: "Tab \(index)",
                url: nil,
                symbol: "globe",
                placement: .current
            )
        }
        let space = SpaceState.Seed(
            id: UUID(fixed: 470),
            profileID: UUID(fixed: 471),
            name: "Coalescing",
            symbol: "memorychip",
            accent: .teal,
            folders: [],
            tabs: tabs
        )
        let browser = BrowserStore.hostingPages(
            SessionState.Seed(spaces: [space]),
            showing: space.id,
            tabs: shownTabs(in: [space], tabs: [space.id: tabs[0].id])
        )
        let pages = MobileBrowserPageStore(
            browser: browser,
            usesEphemeralWebsiteDataStores: true
        )
        // Another window of the same workspace: its pages are relieved by the
        // same squeeze, which the core still answers once.
        let registry = MobileBrowserPageStoreRegistry(primary: pages)
        registry.register(
            MobileBrowserPageStore(browser: browser.makeWindowStore(), usesEphemeralWebsiteDataStores: true))
        let monitor = BrowserMemoryPressureMonitor(core: browser.core) { registry.liveStores }
        let squeeze = Date()

        for tab in tabs {
            browser.selectTab(tab.id)
            pages.select()
            try await showDocument(in: try XCTUnwrap(pages.activePage))
        }

        // Mobile keeps at most 4 live tab pages under its core livePageBudget
        // (tabs[4...7] remain resident after visiting tabs[0...7]).
        XCTAssertEqual(pages.residentPageCount, 4)

        // Warning pressure on Mobile releases only the oldest eligible off-screen tab.
        monitor.relieve(.warning, at: squeeze)
        XCTAssertEqual(pages.residentPageCount, 3)
        XCTAssertFalse(pages.containsResidentPage(for: tabs[4].id))
        XCTAssertTrue(pages.containsResidentPage(for: tabs[7].id))

        // Critical pressure on Mobile releases every eligible off-screen tab, keeping the shown tab.
        monitor.relieve(.critical, at: squeeze.addingTimeInterval(1))
        XCTAssertEqual(pages.residentPageCount, 1)
        XCTAssertTrue(pages.containsResidentPage(for: tabs[7].id))
        XCTAssertEqual(pages.activePage?.tabID, tabs[7].id)
    }

    /// Media starting in a WebKit page reaches the page's host, which asks
    /// WebKit what the page runs and tells the core, so memory pressure never
    /// decides on media the core has not heard of.
    func testMediaStartingInAPageTellsItsHost() async throws {
        let space = makeSpace(index: 53)
        let tab = try XCTUnwrap(space.tabs.first)
        let browser = BrowserStore.hostingPages(SessionState.Seed(spaces: [space]))
        let opened = try XCTUnwrap(browser.openWebKitPage(in: space.id, for: tab.id))
        defer { opened.core.release(keepingState: false) }
        let host = MediaActivityHost()
        opened.webKit.attach(host)
        let webView = opened.webKit.webView
        webView.loadSimulatedRequest(
            URLRequest(url: try XCTUnwrap(URL(string: "https://media.ohm.test/"))), responseHTML: "<p>Media</p>")
        try await waitUntil(timeout: .seconds(5)) { webView.url != nil && !webView.isLoading }

        _ = try await webView.evaluateJavaScript("document.dispatchEvent(new Event('play')); true")
        try await waitUntil(timeout: .seconds(5)) { host.mediaChanges > 0 }
    }

    /// Has `page` show a document of its own, which the core then holds,
    /// since memory pressure never unloads a page that showed none.
    private func showDocument(in page: MobileBrowserPage) async throws {
        let url = try XCTUnwrap(URL(string: "https://pressure.ohm.test/\(page.tabID.uuidString)"))
        page.webView.loadSimulatedRequest(URLRequest(url: url), responseHTML: "<p>Resident</p>")
        try await waitUntil(timeout: .seconds(5)) { page.corePage.live.url != nil && !page.corePage.live.isLoading }
    }

    private func makeSpace(index: Int) -> SpaceState.Seed {
        let tab = TabState.Seed.startPage(
            id: UUID(fixed: index * 10 + 1),
            placement: .current
        )
        return SpaceState.Seed(
            id: UUID(fixed: index * 10 + 2),
            profileID: UUID(fixed: index * 10 + 3),
            name: "Space \(index)",
            symbol: "circle",
            accent: .indigo,
            folders: [],
            tabs: [tab]
        )
    }

    /// The tab a window shows in each of `spaces`: the one `tabs` names for
    /// it, or else its first tab.
    private func shownTabs(in spaces: [SpaceState.Seed], tabs: [UUID: UUID] = [:]) -> [UUID: UUID] {
        var shown: [UUID: UUID] = [:]
        for space in spaces {
            shown[space.id] = tabs[space.id] ?? space.tabs.first?.id
        }
        return shown
    }

    /// Hosts a compact browser surface in a window whose safe area stands in for
    /// a notched iPhone, laid out far enough to attach its web views.
    private func mountBrowserSurface(
        safeAreaInsets: UIEdgeInsets,
        content: some View
    ) -> UIWindow {
        let controller = UIHostingController(rootView: content)
        controller.additionalSafeAreaInsets = safeAreaInsets
        let window: UIWindow
        if let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene {
            window = UIWindow(windowScene: scene)
            window.frame = CGRect(x: 0, y: 0, width: 393, height: 852)
        } else {
            window = UIWindow(frame: CGRect(x: 0, y: 0, width: 393, height: 852))
        }
        window.rootViewController = controller
        window.isHidden = false
        flushLayout(in: window)
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        flushLayout(in: window)
        return window
    }

    private func flushLayout(in window: UIWindow) {
        window.rootViewController?.view.setNeedsLayout()
        window.rootViewController?.view.layoutIfNeeded()
        window.layoutIfNeeded()
    }

    private func firstWebHostView(in view: UIView) -> MobileBrowserWebHostView? {
        if let host = view as? MobileBrowserWebHostView { return host }
        for subview in view.subviews {
            if let host = firstWebHostView(in: subview) { return host }
        }
        return nil
    }
}

@MainActor
private final class GatedMobileContentRuleListProvider: BrowserContentRuleListProviding {
    private(set) var didStart = false
    private var continuation: CheckedContinuation<Void, Never>?
    private var isResumed = false

    func balancedRuleLists() async throws -> [WKContentRuleList] {
        didStart = true
        if !isResumed {
            await withCheckedContinuation { continuation in
                self.continuation = continuation
            }
        }
        return []
    }

    func resume() {
        guard !isResumed else { return }
        isResumed = true
        let continuation = self.continuation
        self.continuation = nil
        continuation?.resume()
    }
}

@MainActor
private final class RecordingMobileWebsiteDataStoreRemover:
    BrowserEngineProfileRemoving
{
    private(set) var removedProfileIDs: [UUID] = []

    func removeProfile(_ profileID: UUID, ephemeral: Bool) async throws {
        removedProfileIDs.append(profileID)
    }
}

/// A WebKit page's host that counts how often the page said its media may
/// have changed.
@MainActor
private final class MediaActivityHost: WebKitPageHosting {
    private(set) var mediaChanges = 0

    func ask(_ asked: ScriptDialogAsked, dismissal: BrowserPromptDismissal) {}

    func ask(_ asked: AuthenticationAsked, dismissal: BrowserPromptDismissal) {}

    func ask(_ asked: PermissionAsked, dismissal: BrowserPromptDismissal) {}

    func prepareToLoad(_ url: URL) {}

    func mediaActivityMayHaveChanged() {
        mediaChanges += 1
    }

    func historyMayHaveChanged() {}

    func receiveCredentialMessage(_ message: WKScriptMessage) {}

    func receiveCosmeticFilterMessage(_ message: WKScriptMessage) {}
}
