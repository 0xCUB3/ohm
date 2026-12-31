import Combine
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
        let access = BrowserSpaceAccessController(core: browser.core)
        let model = MobileBrowserRootModel(
            browser: browser,
            pages: pages,
            spaceAccess: access,
            windowState: nil,
            startupBehavior: .lastActiveTab
        )
        let transientBrowsing = BrowserTransientBrowsingCoordinator()
        let shell = OrbitMobileShellView(
            model: model,
            dataDeleter: MobileBrowserPageStoreRegistry(primary: pages),
            transientBrowsing: transientBrowsing,
            togglePrivateBrowsing: {}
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

        model.showAsk()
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

    /// A launch into a locked Space shows none of its pages, whether or not
    /// the content rules have compiled, and unlocking it shows the selected tab.
    func testUnlockingASpaceWhileRulesCompileActivatesItsSelectedTab() async throws {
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
        let access = BrowserSpaceAccessController(core: browser.core)
        let model = MobileBrowserRootModel(
            browser: browser,
            pages: pages,
            spaceAccess: access,
            windowState: nil,
            startupBehavior: .lastActiveTab
        )

        model.prepareBrowser()
        XCTAssertTrue(model.hasPreparedBrowser)
        XCTAssertNil(pages.activePage)

        browser.unlockForTesting(locked)
        XCTAssertFalse(model.selectedSpaceIsLocked)
        model.selectionChanged()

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

    /// Cold tab restoration reads archived state off the main thread, keeps
    /// rapid reselection and queued navigation consistent, and never leaks a
    /// stale page into a locked Space.
    func testColdTabRestorationDoesNotBlockMainThreadAndGuardsReselectionAndLock() async throws {
        let root = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("ohm-mobile-cold-restore-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let baseArchive = BrowserTabStateArchive(rootDirectory: root)
        let firstURL = try XCTUnwrap(URL(string: "https://cold-mobile.ohm.test/one"))
        let secondURL = try XCTUnwrap(URL(string: "https://cold-mobile.ohm.test/two"))
        let nextURL = try XCTUnwrap(URL(string: "about:blank#next"))

        var space = makeSpace(index: 210)
        let firstTab = TabState.Seed(id: UUID(fixed: 2101), title: "First", url: firstURL, placement: .current)
        let secondTab = TabState.Seed(id: UUID(fixed: 2102), title: "Second", url: secondURL, placement: .current)
        space.tabs = [firstTab, secondTab]

        let seedBrowser = BrowserStore.hostingPages(
            SessionState.Seed(spaces: [space]), showing: space.id, tabs: [space.id: firstTab.id])
        let seedPages = MobileBrowserPageStore(
            browser: seedBrowser, usesEphemeralWebsiteDataStores: false, tabStateArchive: baseArchive)
        seedPages.select()
        try await waitUntil("seed first page opened", timeout: .seconds(5)) { seedPages.activePage != nil }
        let seedPage = try XCTUnwrap(seedPages.activePage)
        seedPage.webView.loadSimulatedRequest(URLRequest(url: firstURL), responseHTML: "<p>One</p>")
        try await waitUntil("seed first page loaded", timeout: .seconds(5)) {
            seedPage.webView.url == firstURL && !seedPage.webView.isLoading
        }
        seedPages.archiveResidentTabStates()
        await seedPages.flushPendingTabStateWrites()
        let relaunched = try XCTUnwrap(seedBrowser.spaceModel(space.id)).value.seed
        seedPages.reconcile(validTabIDs: [])

        let archive = GatedMobileTabStateArchive(baseArchive)
        let browser = BrowserStore.hostingPages(
            SessionState.Seed(spaces: [relaunched]), showing: relaunched.id, tabs: [relaunched.id: firstTab.id])
        let pages = MobileBrowserPageStore(
            browser: browser, usesEphemeralWebsiteDataStores: false, tabStateArchive: archive)
        defer { pages.reconcile(validTabIDs: []) }

        archive.close()
        browser.selectTab(firstTab.id)
        pages.select()
        XCTAssertNil(pages.activePage, "Cold tab selection must return immediately without blocking on disk reads.")
        XCTAssertTrue(pages.selectAndNavigate(to: nextURL.absoluteString))
        browser.selectTab(secondTab.id)
        pages.select()
        browser.selectTab(firstTab.id)
        pages.select()
        archive.open()

        try await waitUntil("cold tab restored with queued navigation", timeout: .seconds(5)) {
            pages.activePage?.tabID == firstTab.id && pages.activePage?.webView.url == nextURL
        }
        XCTAssertFalse(archive.readOnMainThread)
        let residentPage = try XCTUnwrap(pages.activePage)
        XCTAssertFalse(pages.containsResidentPage(for: secondTab.id))

        // Reselecting an already-resident page is immediate with zero archive read.
        archive.close()
        browser.selectTab(firstTab.id)
        pages.select()
        XCTAssertTrue(pages.activePage === residentPage)
        XCTAssertTrue(archive.readTabIDs.isEmpty)
        archive.open()

        // Locking a Space while a cold read is in flight discards the restoration.
        var locked = makeSpace(index: 211)
        let lockedTab = TabState.Seed(id: UUID(fixed: 2111), title: "Secret", url: firstURL, placement: .current)
        locked.tabs = [lockedTab]
        locked.settings.accessPolicy = .deviceOwnerAuthentication
        let lockedBrowser = BrowserStore.hostingPages(
            SessionState.Seed(spaces: [locked]), showing: locked.id, tabs: [locked.id: lockedTab.id])
        let lockedAccess = BrowserSpaceAccessController(core: lockedBrowser.core)
        let lockedPages = MobileBrowserPageStore(
            browser: lockedBrowser, usesEphemeralWebsiteDataStores: false, tabStateArchive: archive)
        defer { lockedPages.reconcile(validTabIDs: []) }
        lockedBrowser.unlockForTesting(locked)
        archive.close()
        lockedPages.select()
        XCTAssertNil(lockedPages.activePage)
        let waited = await archive.waitForReads(1)
        XCTAssertTrue(waited)
        lockedAccess.lockAll()
        lockedPages.relockProtectedSpace(try XCTUnwrap(lockedBrowser.spaceModel(locked.id)))
        archive.open()
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertNil(lockedPages.activePage)
        XCTAssertFalse(lockedPages.containsResidentPage(for: lockedTab.id))
    }

    /// Duplicate `select()` calls for the same Space/tab presentation skip credential
    /// reconciliation, while explicit reconciliation, deactivation, and tab switches run it.
    func testDuplicateSelectSkipsCredentialReconciliationUntilSelectionChanges() throws {
        var space = makeSpace(index: 212)
        let firstTab = TabState.Seed(id: UUID(fixed: 2121), title: "First", url: nil, placement: .current)
        let secondTab = TabState.Seed(id: UUID(fixed: 2122), title: "Second", url: nil, placement: .current)
        space.tabs = [firstTab, secondTab]
        let browser = BrowserStore.hostingPages(
            SessionState.Seed(spaces: [space]), showing: space.id, tabs: [space.id: firstTab.id])
        let pages = MobileBrowserPageStore(browser: browser, usesEphemeralWebsiteDataStores: true)

        pages.select()
        let firstPage = try XCTUnwrap(pages.activePage)
        XCTAssertTrue(firstPage.isCredentialAccessEnabled)

        // Mutate the page flag directly to observe whether subsequent calls reconcile.
        firstPage.setCredentialAccessEnabled(false)
        pages.select()
        XCTAssertFalse(firstPage.isCredentialAccessEnabled, "Duplicate select() must be an O(1) no-op.")

        pages.reconcileCredentialAccess()
        XCTAssertTrue(firstPage.isCredentialAccessEnabled, "Explicit reconcileCredentialAccess() must still run.")

        firstPage.setCredentialAccessEnabled(false)
        browser.selectTab(secondTab.id)
        pages.select()
        XCTAssertTrue(firstPage.isCredentialAccessEnabled, "Switching tabs must reconcile credentials.")

        firstPage.setCredentialAccessEnabled(false)
        pages.deactivatePagePresentation()
        pages.select()
        XCTAssertTrue(firstPage.isCredentialAccessEnabled, "Selecting after deactivation must reconcile credentials.")
    }

    func testRotatingDuringElementFullscreenKeepsWebKitInControlUntilExit() async throws {
        let (window, model) = try await mountWebPage()
        let controller = try XCTUnwrap(window.rootViewController)
        let webView = try XCTUnwrap(model.selectedPage?.webView)
        let host = try XCTUnwrap(webView.superview as? MobileBrowserWebHostView)
        window.makeKeyAndVisible()
        try await webView.evaluateJavaScript("void document.body.requestFullscreen()")
        try await waitUntil("WebKit entered fullscreen") { webView.fullscreenState == .inFullscreen }
        let fullscreenWindow = try XCTUnwrap(webView.window)
        XCTAssertFalse(fullscreenWindow === window)

        controller.traitOverrides.horizontalSizeClass = .regular
        controller.traitOverrides.verticalSizeClass = .compact
        flushLayout(in: window)
        try await waitUntil("landscape traits applied") {
            controller.view.traitCollection.horizontalSizeClass == .regular
        }
        flushLayout(in: window)
        XCTAssertTrue(webView.window === fullscreenWindow)
        XCTAssertTrue(host.window === window)

        try await webView.evaluateJavaScript("void document.exitFullscreen()")
        try await waitUntil("page returned to the browser") {
            self.flushLayout(in: window)
            return webView.fullscreenState == .notInFullscreen && webView.window === window && model.isWide
        }
        XCTAssertTrue(webView.superview === firstWebHostView(in: window))
        XCTAssertTrue(webView.isUserInteractionEnabled)

        try await webView.evaluateJavaScript("void document.body.requestFullscreen()")
        try await waitUntil("WebKit reentered fullscreen from the new host") {
            webView.fullscreenState == .inFullscreen && webView.window !== window
        }
        try await webView.evaluateJavaScript("void document.exitFullscreen()")
        try await waitUntil("page returned to the new host") {
            webView.fullscreenState == .notInFullscreen && webView.window === window
        }
        XCTAssertTrue(webView.superview === firstWebHostView(in: window))
    }

    func testPageNavigationRecoversWhenKeyboardHideIsMissing() async throws {
        let (window, model) = try await mountWebPage()
        window.makeKeyAndVisible()
        let screen = try XCTUnwrap(window.windowScene?.screen)
        let webView = try XCTUnwrap(model.selectedPage?.webView)
        func send(_ name: Notification.Name, overlap: CGFloat) {
            let frame = CGRect(x: 0, y: window.bounds.maxY - overlap, width: window.bounds.width, height: 300)
            NotificationCenter.default.post(
                name: name, object: screen,
                userInfo: [UIResponder.keyboardFrameEndUserInfoKey: window.convert(frame, to: screen.coordinateSpace)])
        }
        defer { send(UIResponder.keyboardWillHideNotification, overlap: 0) }

        send(UIResponder.keyboardWillShowNotification, overlap: 0)
        XCTAssertFalse(model.presentation.isKeyboardShown)
        XCTAssertEqual(model.presentation.bars, .full)
        send(UIResponder.keyboardWillShowNotification, overlap: 300)
        XCTAssertEqual(model.presentation.bars, .hidden)
        send(UIResponder.keyboardWillChangeFrameNotification, overlap: 0)
        XCTAssertFalse(model.presentation.isKeyboardShown)
        XCTAssertEqual(model.presentation.bars, .full)

        let insets = webView.obscuredContentInsets
        try await webView.evaluateJavaScript("void document.body.requestFullscreen()")
        try await waitUntil("WebKit took the key window") { webView.fullscreenState == .inFullscreen }
        send(UIResponder.keyboardWillShowNotification, overlap: 300)
        send(UIResponder.keyboardDidShowNotification, overlap: 300)
        try await webView.evaluateJavaScript("void document.exitFullscreen()")
        try await waitUntil("browser became key again") { window.isKeyWindow && webView.window === window }
        flushLayout(in: window)
        XCTAssertEqual(model.presentation.bars, .full)
        XCTAssertEqual(webView.obscuredContentInsets, insets)
    }

    private func mountWebPage() async throws -> (UIWindow, MobileBrowserRootModel) {
        var space = makeSpace(index: 213)
        let webTab = TabState.Seed(
            id: UUID(fixed: 2131),
            title: "Example",
            url: URL(string: "https://taps.ohm.test/"),
            placement: .current
        )
        space.tabs = [webTab]
        let browser = BrowserStore.hostingPages(
            SessionState.Seed(spaces: [space]),
            showing: space.id,
            tabs: [space.id: webTab.id]
        )
        let pages = MobileBrowserPageStore(browser: browser, usesEphemeralWebsiteDataStores: true)
        let access = BrowserSpaceAccessController(core: browser.core)
        let model = MobileBrowserRootModel(
            browser: browser,
            pages: pages,
            spaceAccess: access,
            windowState: nil,
            startupBehavior: .lastActiveTab
        )
        let shell = OrbitMobileShellView(
            model: model,
            dataDeleter: MobileBrowserPageStoreRegistry(primary: pages),
            transientBrowsing: BrowserTransientBrowsingCoordinator(),
            togglePrivateBrowsing: {}
        )
        let window = mountBrowserSurface(
            safeAreaInsets: UIEdgeInsets(top: 59, left: 0, bottom: 34, right: 0),
            content: shell
        )
        addTeardownBlock { @MainActor in
            window.isHidden = true
            window.rootViewController = nil
        }

        try await waitUntil("browser prepared", timeout: .seconds(5)) { model.hasPreparedBrowser }
        try await waitUntil("page selected", timeout: .seconds(5)) { pages.activePage?.tabID == webTab.id }
        try await showDocument(in: try XCTUnwrap(pages.activePage))
        try await waitUntil("web host mounted", timeout: .seconds(5)) {
            self.flushLayout(in: window)
            return self.firstWebHostView(in: window) != nil
        }

        return (window, model)
    }

    /// Loaded webpages in the iPhone shell must receive mid-page taps in both
    /// Light and Dark appearances without being intercepted by bottom-bar
    /// scrims or overview transition hosting views.
    func testMountedIPhoneWebPageReceivesMidPageTapsInLightAndDarkMode() async throws {
        let (window, _) = try await mountWebPage()

        for style in [UIUserInterfaceStyle.light, UIUserInterfaceStyle.dark] {
            window.overrideUserInterfaceStyle = style
            flushLayout(in: window)
            try await Task.sleep(for: .milliseconds(50))
            flushLayout(in: window)

            let webHost = try XCTUnwrap(firstWebHostView(in: window))
            let hit = window.hitTest(CGPoint(x: 196, y: 400), with: nil)
            XCTAssertNotNil(hit)
            XCTAssertTrue(
                hit?.isDescendant(of: webHost) == true,
                "Mid-page tap in \(style == .dark ? "Dark" : "Light") mode hit \(String(describing: hit)) instead of the webpage host."
            )
        }
    }

    /// The keyboard never covers the field someone types in, whichever way the
    /// site lays its page out, and the page rests where it was once it leaves.
    func testKeyboardNeverCoversTheFocusedField() async throws {
        let (window, model) = try await mountWebPage()
        // The keyboard covers the screen's bottom, so the browser fills the screen.
        window.rootViewController?.additionalSafeAreaInsets = .zero
        window.frame = try XCTUnwrap(window.windowScene).coordinateSpace.bounds
        window.makeKeyAndVisible()
        flushLayout(in: window)
        let webView = try XCTUnwrap(model.selectedPage?.webView)

        let rows = String(repeating: "<p>Row</p>", count: 60)
        // WebKit zooms in on a field with smaller text, which would move the page too.
        let field = "<textarea id='field' style='flex:none;height:50px;font-size:16px'></textarea>"
        func chat(_ height: String) -> String {
            """
            <style>html, body { height: \(height); overflow: hidden }
            main { height: \(height); display: flex; flex-direction: column }
            section { flex: 1; overflow: auto; min-height: 0 }</style>
            <main><section>\(rows)</section>\(field)</main>
            """
        }
        let head = "<meta name='viewport' content='width=device-width'><style>body { margin: 0 }</style>"
        let layouts: KeyValuePairs = [
            "100%": chat("100%"), "100dvh": chat("100dvh"), "100vh": chat("100vh"),
            "fixed": "\(rows)<div style='position:fixed;bottom:0'>\(field)</div>",
            "tall, top": field + rows, "tall, middle": rows + field + rows, "tall, bottom": rows + field,
        ]
        // Quirks mode sizes the root element differently from the sites this stands for.
        let mode = try await webView.evaluateJavaScript("document.compatMode") as? String
        XCTAssertEqual(mode, "CSS1Compat")

        var keyboardTop: CGFloat?
        let screen = try XCTUnwrap(window.windowScene?.screen)
        let center = NotificationCenter.default
        let keyboard = center.publisher(for: UIResponder.keyboardDidShowNotification, object: screen)
            .merge(with: center.publisher(for: UIResponder.keyboardDidHideNotification, object: screen))
            .sink { notification in
                let overlap = window.keyboardOverlap(from: notification)
                // An accessory bar alone covers far less than a keyboard.
                keyboardTop = overlap > 200 ? window.bounds.maxY - overlap : nil
            }
        defer { keyboard.cancel() }

        for (name, body) in layouts {
            let content = "<head>\(head)</head><body>\(body)</body>"
            _ = try await webView.callAsyncJavaScript(
                """
                document.documentElement.innerHTML = content;
                scrollTo(0, 0);
                await new Promise(done => requestAnimationFrame(() => requestAnimationFrame(done)));
                """, arguments: ["content": content], contentWorld: .page)
            let resting = webView.scrollView.adjustedContentInset
            let layoutHeight = try await webView.evaluateJavaScript("document.documentElement.clientHeight") as? Int

            webView.becomeFirstResponder()
            _ = try await webView.evaluateJavaScript("document.getElementById('field').focus()")
            try await waitUntil("\(name) keyboard shown", timeout: .seconds(5)) { keyboardTop != nil }
            let covered = try XCTUnwrap(keyboardTop)
            func fieldFrame() async throws -> CGRect {
                let script = """
                    (() => { const r = document.getElementById('field').getBoundingClientRect();
                    return [r.top + scrollY, r.height] })()
                    """
                let values = try await webView.evaluateJavaScript(script) as? [Double]
                let (top, height) = (try XCTUnwrap(values?.first), try XCTUnwrap(values?.last))
                return webView.scrollView.convert(CGRect(x: 0, y: top, width: 1, height: height), to: nil)
            }
            try await waitUntil("\(name) field clear of the keyboard", timeout: .seconds(3)) {
                let frame = try await fieldFrame()
                return frame.minY >= resting.top - 1 && frame.maxY <= covered + 1
            }
            let typingHeight = try await webView.evaluateJavaScript("document.documentElement.clientHeight") as? Int
            XCTAssertEqual(typingHeight, layoutHeight, "The keyboard laid \(name) out again.")

            _ = try await webView.evaluateJavaScript("document.activeElement.blur()")
            try await waitUntil("\(name) keyboard gone and insets restored", timeout: .seconds(5)) {
                keyboardTop == nil && webView.scrollView.adjustedContentInset == resting
            }
        }
    }

    /// Marking an outgoing host covered must not disable user interaction on a
    /// `WKWebView` that has already moved to a newer host, and reattaching
    /// restores the surviving host's covered state.
    func testWebHostCoverageDoesNotDisableWebViewMovedToAnotherHost() {
        let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 320, height: 480))
        let oldHost = MobileBrowserWebHostView(frame: CGRect(x: 0, y: 0, width: 320, height: 480))
        let newHost = MobileBrowserWebHostView(frame: CGRect(x: 0, y: 0, width: 320, height: 480))

        oldHost.attach(webView)
        newHost.attach(webView)
        XCTAssertTrue(webView.superview === newHost)
        XCTAssertTrue(webView.isUserInteractionEnabled)

        oldHost.setCovered(true)
        XCTAssertTrue(
            webView.isUserInteractionEnabled,
            "An outgoing host must not disable touches on a web view owned by another host."
        )

        newHost.setCovered(true)
        XCTAssertFalse(webView.isUserInteractionEnabled)

        newHost.setCovered(false)
        XCTAssertTrue(webView.isUserInteractionEnabled)

        // When the newer host lets go, the surviving host's covered state applies.
        oldHost.setCovered(false)
        newHost.setCovered(true)
        newHost.detach(stopsLoading: false)
        XCTAssertTrue(webView.superview === oldHost)
        XCTAssertTrue(webView.isUserInteractionEnabled)
    }

    /// Has `page` show a document of its own, which the core then holds,
    /// since memory pressure never unloads a page that showed none.
    private func showDocument(in page: MobileBrowserPage) async throws {
        let url = try XCTUnwrap(URL(string: "https://pressure.ohm.test/\(page.tabID.uuidString)"))
        page.webView.loadSimulatedRequest(URLRequest(url: url), responseHTML: "<!doctype html><p>Resident</p>")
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

private final class GatedMobileTabStateArchive: BrowserTabStateArchiving, @unchecked Sendable {
    private let base: BrowserTabStateArchive
    private let condition = NSCondition()
    private var isOpen = true
    private var waiting = 0
    private var reads: [UUID] = []
    private var sawMainThread = false

    var readTabIDs: [UUID] { condition.withLock { reads } }
    var readOnMainThread: Bool { condition.withLock { sawMainThread } }

    init(_ base: BrowserTabStateArchive) { self.base = base }

    func close() {
        condition.withLock {
            isOpen = false
            reads = []
        }
    }

    func open() {
        condition.withLock {
            isOpen = true
            condition.broadcast()
        }
    }

    @MainActor
    func waitForReads(_ count: Int) async -> Bool {
        for _ in 0..<200 {
            if condition.withLock({ waiting }) >= count { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return false
    }

    func archivedState(profileID: UUID, tabID: UUID) -> Data? {
        let isMainThread = Thread.isMainThread
        condition.withLock {
            reads.append(tabID)
            sawMainThread = sawMainThread || isMainThread
            waiting += 1
            let deadline = Date(timeIntervalSinceNow: 10)
            while !isOpen, condition.wait(until: deadline) {}
            waiting -= 1
        }
        return base.archivedState(profileID: profileID, tabID: tabID)
    }

    func archive(interactionState: Data, url: URL?, history: Data?, profileID: UUID, tabID: UUID) {
        base.archive(interactionState: interactionState, url: url, history: history, profileID: profileID, tabID: tabID)
    }

    func removeState(profileID: UUID, tabID: UUID) { base.removeState(profileID: profileID, tabID: tabID) }
    func removeStates(profileID: UUID) { base.removeStates(profileID: profileID) }
    func pruneStates(keeping tabIDsByProfileID: [UUID: Set<UUID>]) { base.pruneStates(keeping: tabIDsByProfileID) }
    func flushPendingWrites() async { await base.flushPendingWrites() }
}
