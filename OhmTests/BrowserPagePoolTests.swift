import AppKit
import WebKit
import XCTest

@testable import Ohm

@MainActor
final class BrowserPagePoolTests: XCTestCase {
    // MARK: - Variables

    /// Which tab each fixture Space shows. Selection is window state, so fixtures keep it beside the session.
    private var fixtureSelections: [UUID: UUID] = [:]

    // MARK: - Actions - Pool & Isolation

    func testCredentialAccessReconcilesAcrossAnExistingSpacePage() throws {
        let browser = BrowserStore.hostingPages(.preview)
        let pool = BrowserPagePool(browser: browser)
        pool.select()
        XCTAssertTrue(try XCTUnwrap(pool.activePage).isCredentialAccessEnabled)

        let space = try XCTUnwrap(browser.shownSpace)
        let disabled = CredentialPreferences(
            isEnabled: false, syncsOhmPasswordsWithICloud: false, alsoOffersSaveToSystemPasswords: false,
            neverSavedSites: [])
        browser.updateCredentialPreferences(disabled, in: space.id)
        pool.reconcileCredentialAccess()
        XCTAssertFalse(try XCTUnwrap(pool.activePage).isCredentialAccessEnabled)
    }

    /// The address field opens on the shown tab's address, never on the page of the one shown before it.
    func testTheShownAddressIsNeverAnotherTabs() throws {
        let first = TabState.Seed(title: "First", url: URL(string: "https://first.ohm.test"), placement: .current)
        let second = TabState.Seed(title: "Second", url: URL(string: "https://second.ohm.test"), placement: .current)
        let space = makeSpace(tabs: [first, second], selectedTabID: first.id)
        let browser = hosting(space)
        let pool = BrowserPagePool(browser: browser)
        present(pool, tab: first.id, in: space.id)
        XCTAssertEqual(URL(string: pool.shownAddress)?.host(), "first.ohm.test")

        browser.selectTab(second.id)
        XCTAssertEqual(URL(string: pool.shownAddress)?.host(), "second.ohm.test")
    }

    func testPrivatePoolReusesOneEphemeralStorePerSpaceWithoutCredentialsOrExtensions() throws {
        let firstTab = TabState.Seed.startPage()
        let secondTab = TabState.Seed.startPage()
        let firstSpace = makeSpace(tabs: [firstTab], selectedTabID: firstTab.id)
        let secondSpace = makeSpace(tabs: [secondTab], selectedTabID: secondTab.id)
        let pool = BrowserPagePool(browser: hosting(firstSpace, secondSpace), workspaceKind: .private)

        present(pool, tab: firstTab.id, in: firstSpace.id)
        let firstPage = try XCTUnwrap(pool.activePage)
        let configuration = firstPage.webView.configuration
        let firstStore = configuration.websiteDataStore
        let scriptSources = configuration.userContentController.userScripts.map(\.source)

        XCTAssertFalse(firstStore.isPersistent)
        XCTAssertNil(firstStore.identifier)
        XCTAssertFalse(firstPage.isCredentialAccessEnabled)
        XCTAssertFalse(scriptSources.contains(BrowserCredentialContentBridge.source))
        if #available(macOS 15.4, *) {
            XCTAssertNil(configuration.webExtensionController)
        }
        // Order of script install is not the contract; page-world shims pair a per-install handshake preamble
        // with a static shared body so WebKit can cache compiled bytecode across tabs.
        let pageWorldPreambles = scriptSources.filter {
            ($0.contains("ohm-popup-hs-") && !$0.contains("__ohmBlockedPopupRelayInstalled"))
                || ($0.contains("ohm-geo-hs-") && !$0.contains("__ohmGeolocationRelayInstalled"))
        }
        let pageWorldBodies = scriptSources.filter {
            ($0.contains("ohm-popup-init") && !$0.contains("ohm-popup-hs-"))
                || ($0.contains("ohm-geo-init") && !$0.contains("ohm-geo-hs-"))
        }
        let requiredSources = [
            BrowserPictureInPictureScript.source, WebKitMediaActivityBridge.source,
            BrowserFirstPaintContentBridge.source, BrowserLinkHoverContentBridge.source,
            BrowserLinkDragContentBridge.source, BrowserLinkContextContentBridge.source,
            BrowserCosmeticFilterContentBridge.source, BrowserChallengeContentBridge.source,
        ]
        XCTAssertTrue(
            requiredSources.allSatisfy(scriptSources.contains)
                && scriptSources.contains {
                    $0.contains("ohm-popup-hs-") && $0.contains("__ohmBlockedPopupRelayInstalled")
                }
                && scriptSources.contains {
                    $0.contains("ohm-geo-hs-") && $0.contains("__ohmGeolocationRelayInstalled")
                },
            "Private pages allow browsing bridges, including link pulls and ad blocking, without credential or "
                + "extension scripts. Local note rendering attaches lazily on file navigations."
        )
        XCTAssertTrue(scriptSources.contains { $0.contains("navigator.webdriver") })
        XCTAssertEqual(scriptSources.count, 15)
        XCTAssertEqual(pageWorldPreambles.count, 2)
        XCTAssertEqual(pageWorldBodies.count, 2)
        XCTAssertTrue(
            (pageWorldPreambles + pageWorldBodies).allSatisfy {
                !$0.contains("messageHandlers") && !$0.contains("globalThis.__ohm")
            })

        present(pool, tab: secondTab.id, in: secondSpace.id)
        let secondStore = try XCTUnwrap(pool.activePage).webView.configuration.websiteDataStore
        XCTAssertFalse(firstStore === secondStore)

        present(pool, tab: firstTab.id, in: firstSpace.id)
        XCTAssertTrue(firstStore === (try XCTUnwrap(pool.activePage).webView.configuration.websiteDataStore))
    }

    func testXCTestStandardPoolNeverUsesTheInstalledWebsiteDataStore() throws {
        let tab = TabState.Seed.startPage()
        let pool = BrowserPagePool(browser: hosting(makeSpace(tabs: [tab], selectedTabID: tab.id)))

        present(pool, tab: tab.id, in: try XCTUnwrap(pool.browser.shownSpace?.id))
        let store = try XCTUnwrap(pool.activePage?.webView.configuration.websiteDataStore)
        XCTAssertFalse(store.isPersistent)
        XCTAssertNil(store.identifier)
    }

    func testDeletingASpacesRuntimeDataPreservesAnotherSpacesPageAndPermissions() async throws {
        let deletedTab = TabState.Seed.startPage()
        let retainedTab = TabState.Seed.startPage()
        let deletedSpace = makeSpace(tabs: [deletedTab], selectedTabID: deletedTab.id)
        let retainedSpace = makeSpace(tabs: [retainedTab], selectedTabID: retainedTab.id)
        let permissionCenter = BrowserSitePermissionCenter()
        let remover = RecordingWebsiteDataStoreRemover()
        let pool = BrowserPagePool(
            browser: hosting(deletedSpace, retainedSpace, on: .hostingPages(profileStores: remover)),
            usesEphemeralWebsiteDataStores: false, permissionCenter: permissionCenter)
        let origin = SiteOrigin(scheme: "https", host: "camera.ohm.test", port: 443)
        permissionCenter.setDecision(.grantPersistently, for: .camera, origin: origin, in: deletedSpace.id)
        permissionCenter.setDecision(.denyPersistently, for: .camera, origin: origin, in: retainedSpace.id)
        present(pool, tab: deletedTab.id, in: deletedSpace.id)
        present(pool, tab: retainedTab.id, in: retainedSpace.id)

        try await pool.deleteData(for: .erasing(deletedSpace))

        XCTAssertFalse(pool.retainedTabIDs.contains(deletedTab.id))
        XCTAssertTrue(pool.retainedTabIDs.contains(retainedTab.id))
        XCTAssertEqual(pool.activeTabID, retainedTab.id)
        // The core forgets the deleted Space's own choices once it removes the Space.
        XCTAssertEqual(permissionCenter.records(in: retainedSpace.id).map(\.decision), [.denyPersistently])
        XCTAssertEqual(remover.removedProfileIDs, [deletedSpace.profileID])
    }

    func testPoolRoutesAcceptedHTTPAuthenticationBackToTheExactSpaceStore() async throws {
        let tab = makeTab("Protected")
        let space = makeSpace(tabs: [tab], selectedTabID: tab.id)
        let protectionSpace = URLProtectionSpace(
            host: "accounts.ohm.test", port: 443, protocol: "https", realm: "Members",
            authenticationMethod: NSURLAuthenticationMethodHTTPBasic)
        let credentialSpace = try XCTUnwrap(BrowserHTTPAuthenticationProtectionSpace(protectionSpace))
        let descriptor = CredentialDescriptor(
            spaceID: space.id, origin: credentialSpace.origin, scope: credentialSpace.credentialScope,
            username: "member")
        let storedCredential = BrowserCredential(descriptor: descriptor, password: "stored-secret")
        var savedRequests: [(BrowserHTTPAuthenticationSaveRequest, UUID)] = []
        let saved = expectation(description: "Accepted credential is marked used")
        let pool = BrowserPagePool(
            browser: hosting(space),
            loadHTTPAuthenticationCredential: { requested, spaceID in
                XCTAssertEqual(spaceID, space.id)
                XCTAssertEqual(requested, credentialSpace)
                return storedCredential
            },
            saveHTTPAuthenticationCredential: { request, spaceID in
                savedRequests.append((request, spaceID))
                saved.fulfill()
            })
        present(pool, tab: tab.id, in: space.id)
        let page = try XCTUnwrap(pool.activePage)
        let challenge = URLAuthenticationChallenge(
            protectionSpace: protectionSpace, proposedCredential: nil, previousFailureCount: 0,
            failureResponse: nil, error: nil, sender: PagePoolAuthenticationChallengeSenderStub())

        let resolution = await withCheckedContinuation { continuation in
            page.webView(page.webView, didReceive: challenge) { disposition, credential in
                continuation.resume(returning: (disposition, credential))
            }
        }
        XCTAssertEqual(resolution.0, .useCredential)
        XCTAssertEqual(resolution.1?.user, "member")
        XCTAssertEqual(resolution.1?.password, "stored-secret")
        XCTAssertTrue(savedRequests.isEmpty)

        page.webView(page.webView, didFinish: nil)
        await fulfillment(of: [saved], timeout: 1)
        XCTAssertEqual(savedRequests.count, 1)
        XCTAssertEqual(savedRequests.first?.0.replacing, storedCredential.descriptor)
        XCTAssertEqual(savedRequests.first?.1, space.id)
    }

    // MARK: - Actions - Popups & Quick Windows

    func testPrivatePopupAdoptionStaysInsideThePrivatePool() throws {
        let regular = try makePopupContext()
        let privateContext = try makePopupContext(workspaceKind: .private)
        let popupURL = try XCTUnwrap(URL(string: "https://example.com/popup"))
        let popupWebView = try XCTUnwrap(privateContext.requestPopup(url: popupURL, navigationType: .linkActivated))

        XCTAssertFalse(popupWebView.configuration.websiteDataStore.isPersistent)
        XCTAssertEqual(privateContext.store.shownSpace?.tabs.models.count, 2)
        XCTAssertEqual(regular.store.shownSpace?.tabs.models.count, 1)
        XCTAssertFalse(regular.pool.activePage?.wasOpenedAsPopup == true)
        XCTAssertTrue(privateContext.pool.activePage?.wasOpenedAsPopup == true)
    }

    /// WebKit names no keys for a window a script opens, and Ohm's own reads of a page mark it as an agent's.
    func testAPersonsClickDecidesWhetherAScriptsWindowIsShownWhileThePageIsRead() throws {
        let cases: [(click: NSEvent.ModifierFlags?, shows: Bool)] = [
            ([], true), (.command, false), ([.command, .shift], true), (nil, false),
        ]
        for (click, shows) in cases {
            let context = try makePopupContext()
            let opener = try XCTUnwrap(context.opener.webKitAdapter?.webKitPage)
            let binding = try XCTUnwrap(opener.binding)
            let openerTabID = context.store.shownTab?.id
            if let click { try clickAsPerson(in: context.opener.webView, holding: click) }
            XCTAssertTrue(
                binding.enginePages.agents.evaluate(
                    EvaluatePageScript(pageID: opener.id, evaluationID: UUID(), source: "return 1", world: .agent)))

            let popup = context.requestPopup(url: URL(string: "https://example.com/opened"), navigationType: .other)

            XCTAssertNotNil(popup)
            XCTAssertEqual(context.store.shownSpace?.tabs.models.count, 2)
            XCTAssertEqual(context.store.shownTab?.id != openerTabID, shows, "Holding \(String(describing: click))")
        }
    }

    /// A `target=_blank` link gives its page no `window.opener`, so the page follows the engine chosen for its site.
    /// One that keeps an opener stays beside it.
    func testALinksNewTabFollowsItsSitesEngineUnlessItKeepsAnOpener() async throws {
        for (relation, engine) in [("", EngineKind.chromium), ("opener", .webKit)] {
            let context = try makePopupContext()
            let core = context.store.core
            core.engines.register(IdleChromiumBinding(), isDefault: false)
            let destination = try XCTUnwrap(URL(string: "https://linked.ohm.test/"))
            let site = try XCTUnwrap(SiteOrigin(url: destination))
            try core.send(EditEngineRule(previousOrigin: nil, origin: site, engine: .chromium))
            context.opener.webView.configuration.preferences.javaScriptCanOpenWindowsAutomatically = true
            try await load(try XCTUnwrap(URL(string: "https://opener.ohm.test/")), in: context.opener)
            _ = try await context.opener.webView.evaluateJavaScript(
                """
                const link = document.createElement('a');
                Object.assign(link, { href: '\(destination)', target: '_blank', rel: '\(relation)' });
                document.body.append(link);
                link.click();
                """)
            func openedPage() -> PageStateModel? {
                core.state.pages.values.first { $0.id != context.opener.corePage.id }
            }
            // The address resolves nowhere, so a page that stays may have failed already.
            let headed = await waitUntil {
                openedPage().map { $0.live.pendingURL != nil || $0.live.failure != nil } == true
            }
            XCTAssertTrue(headed)
            XCTAssertEqual(openedPage()?.engine, engine, "rel=\(relation)")
        }
    }

    func testPopupWindowRequestClaimsParkedPageWithGeometryWithoutLoadingOverIt() throws {
        let context = try makePopupContext()
        var presented: [BrowserQuickWindowRequest] = []
        context.pool.popupWindowPresenter = { presented.append($0) }
        let features = StubPopupWindowFeatures(width: 500, height: 600, x: 120, y: 80, toolbarsVisibility: false)
        let popupWebView = try XCTUnwrap(
            context.opener.requestTestPopup(
                url: URL(string: "about:blank"), navigationType: .other, windowFeatures: features))

        XCTAssertEqual(context.store.shownSpace?.tabs.models.count, 1)
        XCTAssertEqual(presented.count, 1)
        let request = try XCTUnwrap(presented.first)
        let openedPageID = try XCTUnwrap(request.openedPageID)
        XCTAssertEqual(request.url.absoluteString, "about:blank")
        XCTAssertEqual(
            request.geometry, BrowserQuickWindowGeometry(width: 500, height: 600, x: 120, y: 80, allowsResizing: true))

        let lease = try XCTUnwrap(context.pool.takePopupWindowPageLease(pageID: openedPageID, url: request.url))
        defer { lease.release() }
        let popupPage = try XCTUnwrap(lease.page)
        XCTAssertTrue(popupPage.webView === popupWebView)
        XCTAssertTrue(popupPage.wasOpenedAsPopup)
        XCTAssertTrue(popupPage.isAwaitingPopupNavigation)
        XCTAssertTrue(context.pool.host.leases(popupPage))
        XCTAssertNil(
            context.pool.host.takePopupWindowPage(openedPageID),
            "Claiming a parked popup must hand off single ownership.")
    }

    func testPrivatePopupWindowStaysIsolatedInPrivatePoolAndSpace() throws {
        let regular = try makePopupContext()
        let privateContext = try makePopupContext(workspaceKind: .private)
        var presented: [BrowserQuickWindowRequest] = []
        privateContext.pool.popupWindowPresenter = { presented.append($0) }
        let features = StubPopupWindowFeatures(width: 480, height: 620, toolbarsVisibility: false)
        let popupWebView = try XCTUnwrap(
            privateContext.opener.requestTestPopup(
                url: URL(string: "about:blank"), navigationType: .linkActivated, windowFeatures: features))

        XCTAssertFalse(popupWebView.configuration.websiteDataStore.isPersistent)
        XCTAssertEqual(regular.store.shownSpace?.tabs.models.count, 1)
        XCTAssertEqual(privateContext.store.shownSpace?.tabs.models.count, 1)
        let request = try XCTUnwrap(presented.first)
        XCTAssertEqual(request.assignment.spaceID, privateContext.store.shownSpace?.id)
        XCTAssertEqual(request.assignment.profileID, privateContext.store.shownSpace?.profileID)
        let lease = try XCTUnwrap(
            privateContext.pool.takePopupWindowPageLease(pageID: try XCTUnwrap(request.openedPageID), url: request.url))
        defer { lease.release() }
        XCTAssertTrue(lease.page?.isPrivateBrowsing == true)
    }

    func testPopupWindowAboutBlankThenLocationPreservesOpenerAndClosesViaScript() async throws {
        let context = try makePopupContext()
        var presented: [BrowserQuickWindowRequest] = []
        var activeLease: BrowserTransientPageLease?
        var closedPageIDs: [UUID] = []
        context.pool.browser.core.followClosedTransientPages(context.pool) { closedPageIDs.append($0.pageID) }
        context.pool.popupWindowPresenter = { request in
            presented.append(request)
            guard let openedPageID = request.openedPageID else { return }
            activeLease = context.pool.takePopupWindowPageLease(pageID: openedPageID, url: request.url)
        }
        context.opener.webView.configuration.preferences.javaScriptCanOpenWindowsAutomatically = true
        try await load(try XCTUnwrap(URL(string: "https://opener.ohm.test/")), in: context.opener)

        let script = """
            (() => {
              const popup = window.open('about:blank', 'ohm-oauth', 'popup,width=480,height=620');
              if (!popup) { return { blocked: true }; }
              popup.document.write('<title>Sign In</title><p id="state">ready</p>');
              popup.document.close();
              const hasOpener = popup.opener === window;
              popup.location.href = 'about:blank#step';
              return { hasOpener, href: popup.location.href };
            })();
            """
        let result = try await context.opener.webView.evaluateJavaScript(script) as? [String: Any]
        defer { activeLease?.release() }

        XCTAssertEqual(result?["hasOpener"] as? Bool, true)
        let request = try XCTUnwrap(presented.first)
        let popupPage = try XCTUnwrap(activeLease?.page)
        XCTAssertEqual(request.url.absoluteString, "about:blank")
        XCTAssertEqual(request.geometry?.width, 480)
        XCTAssertEqual(request.geometry?.height, 620)
        XCTAssertEqual(context.store.shownSpace?.tabs.models.count, 1)

        // Wait for WebKit to commit the scripted location before asking that document to close.
        let destination = try XCTUnwrap(URL(string: "about:blank#step"))
        await waitUntil { popupPage.webView.url == destination && !popupPage.webView.isLoading }
        XCTAssertEqual(popupPage.webView.url, destination)
        let stillConnected = try await popupPage.webView.evaluateJavaScript("window.opener !== null")
        XCTAssertEqual(stillConnected as? Bool, true)
        _ = try await popupPage.webView.evaluateJavaScript("window.close();")
        await waitUntil { closedPageIDs.contains(popupPage.corePage.id) }
        XCTAssertTrue(closedPageIDs.contains(popupPage.corePage.id))
    }

    func testQuickWindowFrameClampsGeometryDefaultsAndConvertsDOMCoordinates() {
        let screen = (
            frame: NSRect(x: 0, y: 0, width: 1440, height: 900),
            visibleFrame: NSRect(x: 0, y: 40, width: 1440, height: 830)
        )
        let chrome: (NSRect) -> NSRect = { NSRect(x: $0.minX, y: $0.minY, width: $0.width, height: $0.height + 28) }
        func popupFrame(_ geometry: BrowserQuickWindowGeometry?, source: NSRect? = nil) -> NSRect {
            BrowserMacWindows.popupFrame(
                for: geometry, sourceFrame: source, fallbackScreen: screen, screens: [screen],
                frameRectForContentRect: chrome)
        }

        let defaultFrame = popupFrame(nil, source: NSRect(x: 200, y: 100, width: 1000, height: 700))
        XCTAssertEqual(defaultFrame.width, BrowserMacWindowKind.quickWindowContentSize.width)
        XCTAssertEqual(defaultFrame.height, BrowserMacWindowKind.quickWindowContentSize.height + 28)
        XCTAssertEqual(defaultFrame.midX, 700, accuracy: 0.5)
        XCTAssertEqual(defaultFrame.midY, 450, accuracy: 0.5)

        let domPlaced = popupFrame(BrowserQuickWindowGeometry(width: 500, height: 600, x: 100, y: 50))
        XCTAssertEqual(domPlaced.size, NSSize(width: 500, height: 628))
        XCTAssertEqual(domPlaced.minX, 100)
        XCTAssertEqual(domPlaced.maxY, 850)

        XCTAssertEqual(popupFrame(BrowserQuickWindowGeometry(width: 5000, height: 5000)), screen.visibleFrame)

        let tiny = popupFrame(BrowserQuickWindowGeometry(width: 50, height: 50, x: -500, y: -500))
        XCTAssertEqual(tiny.width, BrowserMacWindowKind.quickWindowMinimumContentSize.width)
        XCTAssertEqual(tiny.height, BrowserMacWindowKind.quickWindowMinimumContentSize.height + 28)
        XCTAssertEqual(tiny.minX, screen.visibleFrame.minX)
        XCTAssertEqual(tiny.maxY, screen.visibleFrame.maxY)
    }

    // MARK: - Actions - Split View

    func testRelockingASpaceHidesEveryCardOfAnOpenSplitWithoutUnloading() throws {
        let groupID = UUID()
        let first = makeTab("First secret", url: URL(string: "about:blank"), splitGroupID: groupID)
        let second = makeTab("Second secret", url: URL(string: "about:blank"), splitGroupID: groupID)
        let protectedSpace = makeSpace(
            tabs: [first, second], selectedTabID: first.id, accessPolicy: .deviceOwnerAuthentication)
        let openTab = makeTab("Open")
        let openSpace = makeSpace(tabs: [openTab], selectedTabID: openTab.id)
        let browser = hosting(openSpace, protectedSpace)
        browser.unlockForTesting(protectedSpace)
        let pool = BrowserPagePool(browser: browser)

        present(pool, tab: openTab.id, in: openSpace.id)
        present(pool, tab: first.id, in: protectedSpace.id)
        XCTAssertEqual(pool.presentedTabIDs, [first.id, second.id])

        pool.relockProtectedSpace(try XCTUnwrap(pool.browser.spaceModel(protectedSpace.id)))
        XCTAssertTrue(
            pool.presentedTabIDs.isEmpty,
            "Locking a Space must take every card away, not just the focused one.")
        XCTAssertNil(pool.activeTabID)
        for tabID in [first.id, second.id, openTab.id] { XCTAssertTrue(pool.containsResidentPage(for: tabID)) }
    }

    // MARK: - Actions - Archived Tab State

    func testAFreshPoolOnTheSameArchiveRestoresWhatTheOldPoolLeft() async throws {
        let archive = try makeTabStateArchive()
        let firstURL = try XCTUnwrap(URL(string: "https://state.ohm.test/one"))
        let secondURL = try XCTUnwrap(URL(string: "https://state.ohm.test/two"))
        let stateful = makeTab("Stateful")
        let space = makeSpace(tabs: [stateful], selectedTabID: stateful.id)
        let firstBrowser = hosting(space)
        let firstLaunch = makeArchivePool(browser: firstBrowser, archive: archive)

        present(firstLaunch, tab: stateful.id, in: space.id)
        let page = try XCTUnwrap(firstLaunch.activePage)
        try await load(firstURL, in: page)
        try await load(secondURL, in: page)
        // What a scene resigning active does, rather than an eviction.
        firstLaunch.archiveResidentTabStates()
        await firstLaunch.flushPendingTabStateWrites()
        let relaunched = try XCTUnwrap(firstBrowser.spaceModel(space.id)).value.seed
        firstLaunch.reconcile(validTabIDs: [])

        let secondLaunch = makeArchivePool(browser: hosting(relaunched), archive: archive)
        present(secondLaunch, tab: stateful.id, in: space.id)
        await waitUntil { secondLaunch.activePage != nil }
        let restoredPage = try XCTUnwrap(secondLaunch.activePage)
        XCTAssertEqual(restoredPage.webView.url, secondURL)
        XCTAssertEqual(restoredPage.webView.backForwardList.backList.map(\.url), [firstURL])
        secondLaunch.reconcile(validTabIDs: [])
    }

    func testSwitchingAwayAndBackDuringAColdReadKeepsEachTabsOwnHistory() async throws {
        let launch = try await relaunch(tabCount: 30)
        let (pool, archive, space) = (launch.pool, launch.archive, launch.space)
        let (first, second) = (space.tabs[0].id, space.tabs[1].id)
        archive.close()

        for tabID in [first, second, first] {
            present(pool, tab: tabID, in: space.id)
            XCTAssertEqual(pool.activeTabID, tabID)
            XCTAssertNil(pool.activePage, "A cold tab is presented without waiting for its archive.")
        }
        XCTAssertTrue(pool.load(launch.next), "An address opened meanwhile waits for the tab's history.")
        // Switching away and returning before the read finishes must keep the accepted navigation.
        present(pool, tab: second, in: space.id)
        present(pool, tab: first, in: space.id)
        archive.open()
        await waitUntil { pool.activePage?.webView.backForwardList.currentItem?.url == launch.next }

        let page = try XCTUnwrap(pool.activePage)
        XCTAssertEqual(pool.retainedTabIDs, [first], "Only the tab the person stayed on opens a page.")
        XCTAssertEqual(page.webView.backForwardList.currentItem?.url, launch.next)
        XCTAssertEqual(
            page.webView.backForwardList.backList.map(\.url), [ColdLaunch.address(0, "back"), launch.shown(0)])
        XCTAssertFalse(archive.readOnMainThread)
        XCTAssertTrue(Set(archive.readTabIDs).isSubset(of: [first, second]), "Tabs never shown are never read.")

        present(pool, tab: second, in: space.id)
        await waitUntil { pool.activePage != nil }
        try assertRestored(1, of: launch, in: pool)

        archive.close()
        present(pool, tab: first, in: space.id)
        XCTAssertTrue(pool.activePage === page, "A resident tab shows in the same turn.")
        XCTAssertTrue(archive.readTabIDs.isEmpty)
        XCTAssertEqual(pool.retainedTabIDs, [first, second])
        archive.open()
        pool.reconcile(validTabIDs: [])
    }

    func testAColdSplitReadsItsCardsTogether() async throws {
        let launch = try await relaunch(tabCount: 2, splitGroupID: UUID())
        let (pool, archive, space) = (launch.pool, launch.archive, launch.space)
        archive.close()

        present(pool, tab: space.tabs[0].id, in: space.id)
        XCTAssertEqual(pool.presentedTabIDs, space.tabs.map(\.id))
        let readsTogether = await archive.waitForReads(2)
        XCTAssertTrue(readsTogether, "Neither card's read waits for the other's.")
        archive.open()
        await waitUntil { pool.retainedTabIDs.count == 2 }

        for index in space.tabs.indices { try assertRestored(index, of: launch, in: pool) }
        pool.reconcile(validTabIDs: [])
    }

    func testAStateRemovedDuringAColdReadStaysRemoved() async throws {
        let launch = try await relaunch(tabCount: 1)
        let (pool, archive, space) = (launch.pool, launch.archive, launch.space)
        archive.close()

        present(pool, tab: space.tabs[0].id, in: space.id)
        _ = await archive.waitForReads(1)
        pool.host.tabState.removeStates(profileID: space.profileID)
        archive.open()
        await waitUntil { pool.activePage != nil }

        let page = try XCTUnwrap(pool.activePage)
        XCTAssertTrue(page.corePage.history.back.isEmpty)
        XCTAssertTrue(page.webView.backForwardList.backList.isEmpty)
        pool.reconcile(validTabIDs: [])
    }

    func testEnteringASpaceShowsTheColdTabChosenInItRatherThanAStartPage() async throws {
        let launch = try await relaunch(tabCount: 1)
        let (pool, archive, space) = (launch.pool, launch.archive, launch.space)
        archive.close()

        present(pool, tab: space.tabs[0].id, in: space.id)
        // What the window does once it sees another Space selected.
        pool.selectSpace(accessController: BrowserSpaceAccessController(core: pool.browser.core))
        XCTAssertEqual(pool.browser.shownTab?.id, space.tabs[0].id)
        archive.open()
        await waitUntil { pool.activePage != nil }

        try assertRestored(0, of: launch, in: pool)
        pool.reconcile(validTabIDs: [])
    }

    func testPrivateBrowsingArchivesNoTabStateEvenWhenGivenAnArchive() async throws {
        let archive = try makeTabStateArchive()
        let url = try XCTUnwrap(URL(string: "https://state.ohm.test/one"))
        let tab = makeTab("Private")
        let other = makeTab("Other")
        let space = makeSpace(tabs: [tab, other], selectedTabID: tab.id)
        let pool = BrowserPagePool(browser: hosting(space), workspaceKind: .private, tabStateArchive: archive)

        present(pool, tab: tab.id, in: space.id)
        try await load(url, in: try XCTUnwrap(pool.activePage))
        present(pool, tab: other.id, in: space.id)
        pool.archiveResidentTabStates()
        await archive.flushPendingWrites()

        XCTAssertNil(
            archive.archivedState(profileID: space.profileID, tabID: tab.id),
            "Private browsing must leave nothing on disk to restore.")
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: archive.rootDirectory.path),
            "A private pool must not even create the archive's directory.")
    }

    func testDeletingASpaceRemovesItsArchivedTabStates() async throws {
        let archive = try makeTabStateArchive()
        let url = try XCTUnwrap(URL(string: "https://state.ohm.test/one"))
        let tab = makeTab("Deleted")
        let space = makeSpace(tabs: [tab], selectedTabID: tab.id)
        let (survivingProfileID, survivingTabID) = (UUID(), UUID())
        archive.archive(
            interactionState: Data("other space".utf8), url: url, history: nil,
            profileID: survivingProfileID, tabID: survivingTabID)
        let pool = makeArchivePool(
            browser: hosting(space, on: .hostingPages(profileStores: RecordingWebsiteDataStoreRemover())),
            archive: archive)

        present(pool, tab: tab.id, in: space.id)
        try await load(url, in: try XCTUnwrap(pool.activePage))
        pool.unloadPage(for: tab.id)
        await archive.flushPendingWrites()
        XCTAssertNotNil(archive.archivedState(profileID: space.profileID, tabID: tab.id))

        try await pool.deleteData(for: .erasing(space))
        await archive.flushPendingWrites()
        XCTAssertNil(
            archive.archivedState(profileID: space.profileID, tabID: tab.id),
            "Deleting a Space must take its archived session state with it.")
        XCTAssertNotNil(
            archive.archivedState(profileID: survivingProfileID, tabID: survivingTabID),
            "Space deletion must not reach another Space's state.")
    }

    func testRelockingAProtectedSpacePurgesTheStateItsUnloadsLeftBehind() async throws {
        let archive = try makeTabStateArchive()
        let url = try XCTUnwrap(URL(string: "https://state.ohm.test/one"))
        let secret = makeTab("Secret")
        let protectedSpace = makeSpace(
            tabs: [secret], selectedTabID: secret.id, accessPolicy: .deviceOwnerAuthentication)
        let openTab = makeTab("Open")
        let openSpace = makeSpace(tabs: [openTab], selectedTabID: openTab.id)
        let browser = hosting(openSpace, protectedSpace)
        browser.unlockForTesting(protectedSpace)
        let pool = makeArchivePool(browser: browser, archive: archive)

        for (tab, space) in [(openTab, openSpace), (secret, protectedSpace)] {
            present(pool, tab: tab.id, in: space.id)
            try await load(url, in: try XCTUnwrap(pool.activePage))
            // Unload before relock so state is already on disk.
            pool.unloadPage(for: tab.id)
        }
        await archive.flushPendingWrites()
        XCTAssertNotNil(archive.archivedState(profileID: protectedSpace.profileID, tabID: secret.id))

        pool.relockProtectedSpace(try XCTUnwrap(pool.browser.spaceModel(protectedSpace.id)))
        await archive.flushPendingWrites()
        XCTAssertNil(
            archive.archivedState(profileID: protectedSpace.profileID, tabID: secret.id),
            "A relocked Space must leave no page state at rest.")
        XCTAssertNotNil(
            archive.archivedState(profileID: openSpace.profileID, tabID: openTab.id),
            "Relocking one Space must not reach another Space's state.")
    }

    // MARK: - Actions - Picture in Picture

    func testHidingBackgroundPictureInPictureLeavesPlaybackAndSelectionAlone() async throws {
        let video = makeTab("Video")
        let reading = makeTab("Reading")
        let space = makeSpace(tabs: [video, reading], selectedTabID: video.id)
        let pool = BrowserPagePool(browser: hosting(space))
        present(pool, tab: video.id, in: space.id)
        let source = try XCTUnwrap(pool.activePage)
        let webView = source.webView
        // WebKit defers starting media until the page has a visible window.
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 320, height: 180), styleMask: .borderless,
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = webView
        window.orderBack(nil)
        defer { window.close() }
        try await load(ColdLaunch.address(0, "video"), in: source)
        _ = try await webView.callAsyncJavaScript(
            """
            const canvas = document.createElement('canvas');
            const video = document.body.appendChild(document.createElement('video'));
            window.pauses = 0;
            video.onpause = () => window.pauses++;
            video.srcObject = canvas.captureStream();
            canvas.getContext('2d').fillRect(0, 0, 100, 100);
            const timeout = new Promise((_, reject) => setTimeout(() => reject("Playback timed out"), 5000));
            await Promise.race([video.play(), timeout]);
            """, arguments: [:], in: nil, contentWorld: .page)
        source.webView(webView, hasVideoInPictureInPictureDidChange: true)
        // The engine reporter publishes media changes at the end of the run loop turn.
        let floating = await waitUntil { source.live.media.contains(.pictureInPicture) }
        XCTAssertTrue(floating)
        present(pool, tab: reading.id, in: space.id)
        window.contentView = pool.activePage?.webView
        let actions = BrowserCommandActions(
            browser: pool.browser, pages: pool, chrome: BrowserChromeState(), windows: nil,
            spaceAccess: BrowserSpaceAccessController(core: pool.browser.core))
        XCTAssertTrue(actions.canPerform(.togglePictureInPicture))
        actions.perform(.togglePictureInPicture)
        XCTAssertFalse(try XCTUnwrap(source.pictureInPicture).canRestoreSource)
        // A WebKit return callback during dismissal must not activate the source tab.
        source.webViewFullscreenMayReturnToInline(webView)
        source.webView(webView, hasVideoInPictureInPictureDidChange: false)
        let playing = try await webView.evaluateJavaScript("!document.querySelector('video').paused && pauses === 0")
        XCTAssertEqual(playing as? Bool, true)
        XCTAssertEqual(pool.browser.shownTab?.id, reading.id)
        XCTAssertEqual(pool.activeTabID, reading.id)
    }

    func testRefocusingTheSourceWindowAllowsAutomaticPictureInPictureAgain() throws {
        let video = makeTab("Video")
        let space = makeSpace(tabs: [video], selectedTabID: video.id)
        let pool = BrowserPagePool(browser: hosting(space))
        present(pool, tab: video.id, in: space.id)
        let controller = try XCTUnwrap(pool.presentedPage(for: video.id)?.pictureInPicture)
        controller.nativePresentationDidChange(isActive: true)
        controller.exitPictureInPicture()
        controller.nativePresentationDidChange(isActive: false)
        XCTAssertFalse(controller.protectsPageResidency)

        // Stop at the site's permission check so the test never opens a system player.
        var requests = 0
        func leaveTab() {
            controller.requestAutomaticEntry(for: .tabSwitch) {
                requests += 1
                return false
            }
        }
        leaveTab()
        XCTAssertEqual(requests, 0)
        pool.returnPictureInPictureToVisibleSources()
        leaveTab()
        XCTAssertEqual(requests, 1)
    }

    func testHidingPictureInPictureDropsQueuedDeparturesUntilTheSourceReturns() {
        let coordinator = BrowserAutomaticPictureInPictureCoordinator(
            isEnabled: { _ in true }, floatsMutedVideo: { false }, isSystemOccupied: { false })
        let player = FloatingPlayer()
        coordinator.request(from: player, for: .tabSwitch) { true }
        XCTAssertTrue(player.isPictureInPictureActive)
        coordinator.returnToSource(player)
        coordinator.request(from: player, for: .tabSwitch) { true }
        coordinator.hide(player)
        player.isPictureInPictureActive = false
        coordinator.presentationEnded(for: player)
        coordinator.request(from: player, for: .appSwitch) { true }
        XCTAssertFalse(player.isPictureInPictureActive)
        XCTAssertNil(coordinator.automaticClient)

        coordinator.sourceDidAppear(player)
        coordinator.request(from: player, for: .tabSwitch) { true }
        XCTAssertTrue(player.isPictureInPictureActive)
    }

    // MARK: - Mutators

    /// A pool as a relaunch leaves it: no resident pages, and an archive that
    /// holds two pages of history for each of the first two tabs.
    private func relaunch(tabCount: Int, splitGroupID: UUID? = nil) async throws -> ColdLaunch {
        let base = try makeTabStateArchive()
        let tabs = (0..<tabCount).map { makeTab("Tab \($0)", splitGroupID: splitGroupID) }
        let space = makeSpace(tabs: tabs, selectedTabID: tabs[0].id)
        let browser = hosting(space)
        let earlier = makeArchivePool(browser: browser, archive: base)
        for (index, tab) in tabs.prefix(2).enumerated() {
            present(earlier, tab: tab.id, in: space.id)
            let page = try XCTUnwrap(earlier.host.page(for: tab.id))
            try await load(ColdLaunch.address(index, "back"), in: page)
            try await load(ColdLaunch.address(index, "shown"), in: page)
        }
        earlier.archiveResidentTabStates()
        await earlier.flushPendingTabStateWrites()
        let relaunched = try XCTUnwrap(browser.spaceModel(space.id)).value.seed
        earlier.reconcile(validTabIDs: [])
        let archive = GatedTabStateArchive(base)
        return ColdLaunch(
            pool: makeArchivePool(browser: hosting(relaunched), archive: archive), archive: archive, space: relaunched)
    }

    private func assertRestored(
        _ index: Int, of launch: ColdLaunch, in pool: BrowserPagePool, file: StaticString = #filePath,
        line: UInt = #line
    ) throws {
        let page = try XCTUnwrap(pool.host.page(for: launch.space.tabs[index].id), file: file, line: line)
        XCTAssertEqual(page.webView.backForwardList.currentItem?.url, launch.shown(index), file: file, line: line)
        XCTAssertEqual(
            page.webView.backForwardList.backList.map(\.url), [ColdLaunch.address(index, "back")], file: file,
            line: line)
    }

    /// Loads `url` as a simulated response so a back/forward entry exists without a network fixture.
    private func load(_ url: URL, in page: BrowserPage) async throws {
        page.webView.frame = CGRect(x: 0, y: 0, width: 640, height: 480)
        page.webView.loadSimulatedRequest(
            URLRequest(url: url),
            responseHTML: "<!doctype html><html><body style=\"height: 4000px\">\(url.path)</body></html>")
        let loaded = await waitUntil { page.webView.url == url && !page.webView.isLoading }
        if !loaded { XCTFail("Timed out loading \(url).") }
    }

    @discardableResult
    private func waitUntil(attempts: Int = 200, _ condition: () -> Bool) async -> Bool {
        for attempt in 0..<attempts {
            if condition() { return true }
            if attempt < attempts - 1 { try? await Task.sleep(for: .milliseconds(20)) }
        }
        return false
    }

    /// Clicks through the app's event queue, as a person's click arrives and an agent's never does.
    private func clickAsPerson(in webView: WKWebView, holding modifiers: NSEvent.ModifierFlags) throws {
        let event = try XCTUnwrap(
            NSEvent.mouseEvent(
                with: .leftMouseUp, location: .zero, modifierFlags: modifiers,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: 0, context: nil, eventNumber: 0,
                clickCount: 1, pressure: 0))
        NSApp.postEvent(event, atStart: true)
        webView.mouseUp(
            with: try XCTUnwrap(
                NSApp.nextEvent(matching: .leftMouseUp, until: .now + 1, inMode: .default, dequeue: true)))
    }

    private func makeTab(_ title: String, url: URL? = nil, splitGroupID: UUID? = nil) -> TabState.Seed {
        TabState.Seed(title: title, url: url, placement: .current, splitGroupID: splitGroupID)
    }

    private func makeArchivePool(browser: BrowserStore, archive: any BrowserTabStateArchiving) -> BrowserPagePool {
        BrowserPagePool(browser: browser, usesEphemeralWebsiteDataStores: false, tabStateArchive: archive)
    }

    private func makeTabStateArchive() throws -> BrowserTabStateArchive {
        let root = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("ohm-pool-tab-state-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return BrowserTabStateArchive(rootDirectory: root)
    }

    private func makePopupContext(
        workspaceKind: WorkspaceKind = .persistent, tabStateArchive: (any BrowserTabStateArchiving)? = nil
    ) throws -> PopupAdoptionContext {
        let openerTab = makeTab("Opener")
        let space = makeSpace(tabs: [openerTab], selectedTabID: openerTab.id)
        let store = BrowserStore.hostingPages(
            SessionState.Seed(spaces: [space]), showing: space.id, tabs: fixtureSelections)
        let pool = BrowserPagePool(
            browser: store, workspaceKind: workspaceKind, usesEphemeralWebsiteDataStores: tabStateArchive == nil,
            tabStateArchive: tabStateArchive)
        pool.select()
        return PopupAdoptionContext(store: store, pool: pool, opener: try XCTUnwrap(pool.activePage))
    }

    /// A window over a session holding `spaces`, showing the first with the tab each fixture Space shows.
    private func hosting(_ spaces: SpaceState.Seed..., on core: OhmKernel = .hostingPages()) -> BrowserStore {
        .hostingPages(SessionState.Seed(spaces: spaces), showing: spaces.first?.id, tabs: fixtureSelections, core: core)
    }

    private func makeSpace(
        tabs: [TabState.Seed], selectedTabID: UUID, accessPolicy: SpaceAccessPolicy = .open
    ) -> SpaceState.Seed {
        showing(
            selectedTabID,
            in: SpaceState.Seed(
                name: "Test", symbol: "circle", accent: .indigo, tabs: tabs, accessPolicy: accessPolicy))
    }

    private func showing(_ tabID: UUID, in space: SpaceState.Seed) -> SpaceState.Seed {
        fixtureSelections[space.id] = tabID
        return space
    }

    private func present(_ pool: BrowserPagePool, tab tabID: UUID, in spaceID: UUID, at time: Date = .now) {
        pool.browser.selectSpace(spaceID)
        pool.browser.selectTab(tabID)
        pool.select(at: time)
    }
}

/// A pool over a session read back from disk, before any of its tabs has a page.
@MainActor
private struct ColdLaunch {
    let pool: BrowserPagePool
    let archive: GatedTabStateArchive
    let space: SpaceState.Seed
    let next = URL(string: "about:blank#next")!

    static func address(_ index: Int, _ name: String) -> URL {
        URL(string: "https://state.ohm.test/\(index)/\(name)")!
    }

    func shown(_ index: Int) -> URL { Self.address(index, "shown") }
}

/// One opener page, its pool, and the store that owns their tabs, driving the real `WKUIDelegate` entry point.
@MainActor
private struct PopupAdoptionContext {
    let store: BrowserStore
    let pool: BrowserPagePool
    let opener: BrowserPage

    func requestPopup(url: URL?, navigationType: WKNavigationType) -> WKWebView? {
        try? opener.requestTestPopup(url: url, navigationType: navigationType)
    }
}

@MainActor
extension BrowserPage {
    func requestTestPopup(
        url: URL?, navigationType: WKNavigationType, windowFeatures: WKWindowFeatures = WKWindowFeatures()
    ) throws -> WKWebView? {
        let configuration = try XCTUnwrap(webView.configuration.copy() as? WKWebViewConfiguration)
        return webView(
            webView, createWebViewWith: configuration,
            for: StubPopupNavigationAction(url: url, navigationType: navigationType), windowFeatures: windowFeatures)
    }
}

private final class StubPopupWindowFeatures: WKWindowFeatures {
    private let stubWidth: NSNumber?
    private let stubHeight: NSNumber?
    private let stubX: NSNumber?
    private let stubY: NSNumber?
    private let stubToolbarsVisibility: NSNumber?

    init(
        width: Double? = nil, height: Double? = nil, x: Double? = nil, y: Double? = nil,
        toolbarsVisibility: Bool? = nil
    ) {
        stubWidth = width.map(NSNumber.init(value:))
        stubHeight = height.map(NSNumber.init(value:))
        stubX = x.map(NSNumber.init(value:))
        stubY = y.map(NSNumber.init(value:))
        stubToolbarsVisibility = toolbarsVisibility.map(NSNumber.init(value:))
        super.init()
    }

    // Exercise the public feature fallback because the empty superclass reports a non-popup.
    override func responds(to selector: Selector!) -> Bool {
        selector == NSSelectorFromString("_wantsPopup") ? false : super.responds(to: selector)
    }

    override var width: NSNumber? { stubWidth }
    override var height: NSNumber? { stubHeight }
    override var x: NSNumber? { stubX }
    override var y: NSNumber? { stubY }
    override var toolbarsVisibility: NSNumber? { stubToolbarsVisibility }
}

/// A second engine that runs nothing, for the core to move pages to.
@MainActor
final class IdleChromiumBinding: EngineBinding {
    let integration = BrowserEngineRegistration.chromium
    func attach(to engines: Engines) {}
    func run(_ command: EngineCommand) {}
}

/// WebKit never lets an app build a real `WKNavigationAction`, so popup tests stand in for it.
final class StubPopupNavigationAction: WKNavigationAction, BrowserNavigationActionSourceOriginProviding {
    private let stubRequest: URLRequest
    private let stubNavigationType: WKNavigationType
    private let stubModifierFlags: NSEvent.ModifierFlags

    init(url: URL?, navigationType: WKNavigationType, modifierFlags: NSEvent.ModifierFlags = []) {
        var request = URLRequest(url: URL(fileURLWithPath: "/"))
        request.url = url
        stubRequest = request
        stubNavigationType = navigationType
        stubModifierFlags = modifierFlags
        super.init()
    }

    override var request: URLRequest { stubRequest }
    override var navigationType: WKNavigationType { stubNavigationType }
    override var targetFrame: WKFrameInfo? { nil }
    override var modifierFlags: NSEvent.ModifierFlags { stubModifierFlags }
    override var buttonNumber: Int { 0 }
    // The empty superclass holds no action for WebKit's own answer to read.
    override func responds(to selector: Selector!) -> Bool {
        selector == NSSelectorFromString("_hasOpener") ? false : super.responds(to: selector)
    }
    var browserSourceOrigin: SiteOrigin? { nil }
}

@MainActor
private final class RecordingWebsiteDataStoreRemover: BrowserEngineProfileRemoving {
    private(set) var removedProfileIDs: [UUID] = []
    func removeProfile(_ profileID: UUID, ephemeral: Bool) async throws { removedProfileIDs.append(profileID) }
}

private final class PagePoolAuthenticationChallengeSenderStub: NSObject, URLAuthenticationChallengeSender {
    func use(_ credential: URLCredential, for challenge: URLAuthenticationChallenge) {}
    func continueWithoutCredential(for challenge: URLAuthenticationChallenge) {}
    func cancel(_ challenge: URLAuthenticationChallenge) {}
    func performDefaultHandling(for challenge: URLAuthenticationChallenge) {}
    func rejectProtectionSpaceAndContinue(with challenge: URLAuthenticationChallenge) {}
}

@MainActor
private final class FloatingPlayer: BrowserAutomaticPictureInPictureClient {
    var isPictureInPictureActive = false

    func canAutomaticallyEnterPictureInPicture(includesMuted: Bool) -> Bool { !isPictureInPictureActive }

    func beginAutomaticPictureInPicture(includesMuted: Bool, completion: @escaping @MainActor (Bool) -> Void) {
        isPictureInPictureActive = true
        completion(true)
    }

    func cancelAutomaticPictureInPicture() {}
}
