import AppKit
import WebKit
import XCTest

@testable import Ohm

@MainActor
final class BrowserPagePoolTests: XCTestCase {

    func testCredentialAccessReconcilesAcrossAnExistingSpacePage() throws {
        let browser = BrowserStore.hostingPages(.preview)
        let pool = BrowserPagePool(browser: browser)
        pool.select()
        XCTAssertTrue(try XCTUnwrap(pool.activePage).isCredentialAccessEnabled)

        let space = try XCTUnwrap(browser.shownSpace)
        browser.updateCredentialPreferences(
            CredentialPreferences(
                isEnabled: false, syncsOhmPasswordsWithICloud: false, alsoOffersSaveToSystemPasswords: false,
                neverSavedSites: []),
            in: space.id)
        pool.reconcileCredentialAccess()

        XCTAssertFalse(try XCTUnwrap(pool.activePage).isCredentialAccessEnabled)
    }

    func testPrivatePoolReusesOneEphemeralStorePerSpaceWithoutCredentialsOrExtensions() throws {
        let firstTab = TabState.Seed.startPage()
        let secondTab = TabState.Seed.startPage()
        let firstSpace = makeSpace(tabs: [firstTab], selectedTabID: firstTab.id)
        let secondSpace = makeSpace(tabs: [secondTab], selectedTabID: secondTab.id)
        let pool = BrowserPagePool(
            browser: hosting(firstSpace, secondSpace),
            workspaceKind: .private
        )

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
        // The order the page installs its scripts in is not the contract.
        // Page-world shims use a per-install handshake nonce, so match them
        // alongside the isolated `.ohm` relays rather than by nonce value.
        let pageWorldScripts = scriptSources.filter {
            ($0.contains("ohm-popup-hs-") && !$0.contains("__ohmBlockedPopupRelayInstalled"))
                || ($0.contains("ohm-geo-hs-") && !$0.contains("__ohmGeolocationRelayInstalled"))
        }
        XCTAssertTrue(
            scriptSources.contains(BrowserPictureInPictureScript.source)
                && scriptSources.contains(WebKitMediaActivityBridge.source)
                && scriptSources.contains(BrowserFirstPaintContentBridge.source)
                && scriptSources.contains(BrowserLinkHoverContentBridge.source)
                && scriptSources.contains(BrowserLinkDragContentBridge.source)
                && scriptSources.contains(BrowserLinkContextContentBridge.source)
                && scriptSources.contains(BrowserCosmeticFilterContentBridge.source)
                && scriptSources.contains {
                    $0.contains("ohm-popup-hs-") && $0.contains("__ohmBlockedPopupRelayInstalled")
                }
                && scriptSources.contains {
                    $0.contains("ohm-geo-hs-") && $0.contains("__ohmGeolocationRelayInstalled")
                },
            "Private pages allow browsing bridges, including link pulls and ad blocking, without credential or "
                + "extension scripts. Local note rendering attaches lazily on file navigations."
        )
        XCTAssertEqual(scriptSources.count, 11)
        XCTAssertEqual(pageWorldScripts.count, 2)
        XCTAssertTrue(
            pageWorldScripts.allSatisfy {
                !$0.contains("messageHandlers") && !$0.contains("globalThis.__ohm")
            }
        )

        present(pool, tab: secondTab.id, in: secondSpace.id)
        let secondStore = try XCTUnwrap(pool.activePage)
            .webView.configuration.websiteDataStore
        XCTAssertFalse(firstStore === secondStore)

        present(pool, tab: firstTab.id, in: firstSpace.id)
        let restoredFirstStore = try XCTUnwrap(pool.activePage)
            .webView.configuration.websiteDataStore
        XCTAssertTrue(firstStore === restoredFirstStore)
    }

    func testXCTestStandardPoolNeverUsesTheInstalledWebsiteDataStore() throws {
        let tab = TabState.Seed.startPage()
        let space = makeSpace(tabs: [tab], selectedTabID: tab.id)
        let pool = BrowserPagePool(browser: hosting(space))

        present(pool, tab: tab.id, in: space.id)
        let store = try XCTUnwrap(
            pool.activePage?.webView.configuration.websiteDataStore
        )

        XCTAssertFalse(store.isPersistent)
        XCTAssertNil(store.identifier)
    }

    func testDeletingASpacesRuntimeDataPreservesAnotherSpacesPageAndPermissions() async throws {
        let deletedTab = TabState.Seed.startPage()
        let retainedTab = TabState.Seed.startPage()
        let deletedSpace = makeSpace(
            tabs: [deletedTab],
            selectedTabID: deletedTab.id
        )
        let retainedSpace = makeSpace(
            tabs: [retainedTab],
            selectedTabID: retainedTab.id
        )
        let permissionCenter = BrowserSitePermissionCenter()
        let remover = RecordingWebsiteDataStoreRemover()
        let pool = BrowserPagePool(
            browser: hosting(deletedSpace, retainedSpace, on: .hostingPages(profileStores: remover)),
            usesEphemeralWebsiteDataStores: false,
            permissionCenter: permissionCenter
        )
        let origin = SiteOrigin(
            scheme: "https",
            host: "camera.ohm.test",
            port: 443
        )
        permissionCenter.setDecision(
            .grantPersistently,
            for: .camera,
            origin: origin,
            in: deletedSpace.id
        )
        permissionCenter.setDecision(
            .denyPersistently,
            for: .camera,
            origin: origin,
            in: retainedSpace.id
        )
        present(pool, tab: deletedTab.id, in: deletedSpace.id)
        present(pool, tab: retainedTab.id, in: retainedSpace.id)

        try await pool.deleteData(for: .erasing(deletedSpace))

        XCTAssertFalse(pool.retainedTabIDs.contains(deletedTab.id))
        XCTAssertTrue(pool.retainedTabIDs.contains(retainedTab.id))
        XCTAssertEqual(pool.activeTabID, retainedTab.id)
        // The core forgets the deleted Space's own choices once it removes the Space.
        XCTAssertEqual(
            permissionCenter.records(in: retainedSpace.id).map(\.decision),
            [.denyPersistently]
        )
        XCTAssertEqual(remover.removedProfileIDs, [deletedSpace.profileID])
    }

    func testPoolRoutesAcceptedHTTPAuthenticationBackToTheExactSpaceStore() async throws {
        let tab = TabState.Seed(title: "Protected", url: nil, placement: .current)
        let space = makeSpace(tabs: [tab], selectedTabID: tab.id)
        let protectionSpace = URLProtectionSpace(
            host: "accounts.ohm.test",
            port: 443,
            protocol: "https",
            realm: "Members",
            authenticationMethod: NSURLAuthenticationMethodHTTPBasic
        )
        let credentialProtectionSpace = try XCTUnwrap(
            BrowserHTTPAuthenticationProtectionSpace(protectionSpace)
        )
        let storedCredential = BrowserCredential(
            descriptor: CredentialDescriptor(
                spaceID: space.id,
                origin: credentialProtectionSpace.origin,
                scope: credentialProtectionSpace.credentialScope,
                username: "member"
            ),
            password: "stored-secret"
        )
        var savedRequests: [(BrowserHTTPAuthenticationSaveRequest, UUID)] = []
        let saved = expectation(description: "Accepted credential is marked used")
        let pool = BrowserPagePool(
            browser: hosting(space),
            loadHTTPAuthenticationCredential: { requestedProtectionSpace, spaceID in
                XCTAssertEqual(spaceID, space.id)
                XCTAssertEqual(requestedProtectionSpace, credentialProtectionSpace)
                return storedCredential
            },
            saveHTTPAuthenticationCredential: { request, spaceID in
                savedRequests.append((request, spaceID))
                saved.fulfill()
            }
        )
        present(pool, tab: tab.id, in: space.id)
        let page = try XCTUnwrap(pool.activePage)
        let challenge = URLAuthenticationChallenge(
            protectionSpace: protectionSpace,
            proposedCredential: nil,
            previousFailureCount: 0,
            failureResponse: nil,
            error: nil,
            sender: PagePoolAuthenticationChallengeSenderStub()
        )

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

    func testPrivatePopupAdoptionStaysInsideThePrivatePool() throws {
        let popupURL = try XCTUnwrap(URL(string: "https://example.com/popup"))
        let regular = try makePopupContext()
        let privateContext = try makePopupContext(workspaceKind: .private)

        let popupWebView = try XCTUnwrap(
            privateContext.requestPopup(url: popupURL, navigationType: .linkActivated)
        )

        XCTAssertFalse(popupWebView.configuration.websiteDataStore.isPersistent)
        XCTAssertEqual(privateContext.store.shownSpace?.tabs.models.count, 2)
        XCTAssertEqual(regular.store.shownSpace?.tabs.models.count, 1)
        XCTAssertFalse(regular.pool.activePage?.wasOpenedAsPopup == true)
        XCTAssertTrue(
            privateContext.pool.activePage?.wasOpenedAsPopup == true
        )
    }

    func testPopupWindowRequestClaimsParkedPageWithGeometryWithoutLoadingOverIt() throws {
        let context = try makePopupContext()
        var presented: [BrowserQuickWindowRequest] = []
        context.pool.popupWindowPresenter = { presented.append($0) }
        let features = StubPopupWindowFeatures(
            width: 500, height: 600, x: 120, y: 80, toolbarsVisibility: false)

        let popupWebView = try XCTUnwrap(
            context.opener.requestTestPopup(
                url: URL(string: "about:blank"),
                navigationType: .other,
                windowFeatures: features
            )
        )

        XCTAssertEqual(context.store.shownSpace?.tabs.models.count, 1)
        XCTAssertEqual(presented.count, 1)
        let request = try XCTUnwrap(presented.first)
        let openedPageID = try XCTUnwrap(request.openedPageID)
        XCTAssertEqual(request.url.absoluteString, "about:blank")
        XCTAssertEqual(
            request.geometry,
            BrowserQuickWindowGeometry(width: 500, height: 600, x: 120, y: 80, allowsResizing: true)
        )

        let lease = try XCTUnwrap(context.pool.takePopupWindowPageLease(pageID: openedPageID, url: request.url))
        defer { lease.release() }
        let popupPage = try XCTUnwrap(lease.page)
        XCTAssertTrue(popupPage.webView === popupWebView)
        XCTAssertTrue(popupPage.wasOpenedAsPopup)
        XCTAssertTrue(popupPage.isAwaitingPopupNavigation)
        XCTAssertTrue(context.pool.host.leases(popupPage))
        XCTAssertNil(
            context.pool.host.takePopupWindowPage(openedPageID),
            "Claiming a parked popup must hand off single ownership."
        )
    }

    func testPrivatePopupWindowStaysIsolatedInPrivatePoolAndSpace() throws {
        let regular = try makePopupContext()
        let privateContext = try makePopupContext(workspaceKind: .private)
        var presented: [BrowserQuickWindowRequest] = []
        privateContext.pool.popupWindowPresenter = { presented.append($0) }
        let features = StubPopupWindowFeatures(width: 480, height: 620, toolbarsVisibility: false)

        let popupWebView = try XCTUnwrap(
            privateContext.opener.requestTestPopup(
                url: URL(string: "about:blank"),
                navigationType: .linkActivated,
                windowFeatures: features
            )
        )

        XCTAssertFalse(popupWebView.configuration.websiteDataStore.isPersistent)
        XCTAssertEqual(regular.store.shownSpace?.tabs.models.count, 1)
        XCTAssertEqual(privateContext.store.shownSpace?.tabs.models.count, 1)
        let request = try XCTUnwrap(presented.first)
        XCTAssertEqual(request.assignment.spaceID, privateContext.store.shownSpace?.id)
        XCTAssertEqual(request.assignment.profileID, privateContext.store.shownSpace?.profileID)
        let openedPageID = try XCTUnwrap(request.openedPageID)
        let lease = try XCTUnwrap(
            privateContext.pool.takePopupWindowPageLease(pageID: openedPageID, url: request.url)
        )
        defer { lease.release() }
        XCTAssertTrue(lease.page?.isPrivateBrowsing == true)
    }

    func testPopupWindowAboutBlankThenLocationPreservesOpenerAndClosesViaScript() async throws {
        let context = try makePopupContext()
        var presented: [BrowserQuickWindowRequest] = []
        var activeLease: BrowserTransientPageLease?
        var closedPageIDs: [UUID] = []
        context.pool.browser.core.followClosedTransientPages(context.pool) { closed in
            closedPageIDs.append(closed.pageID)
        }
        context.pool.popupWindowPresenter = { request in
            presented.append(request)
            guard let openedPageID = request.openedPageID else { return }
            activeLease = context.pool.takePopupWindowPageLease(pageID: openedPageID, url: request.url)
        }
        context.opener.webView.configuration.preferences.javaScriptCanOpenWindowsAutomatically = true
        try await load(try XCTUnwrap(URL(string: "https://opener.ohm.test/")), in: context.opener)

        let result =
            try await context.opener.webView.evaluateJavaScript(
                """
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
            ) as? [String: Any]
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
        for _ in 0..<200 where popupPage.webView.url != destination || popupPage.webView.isLoading {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(popupPage.webView.url, destination)
        let stillConnected = try await popupPage.webView.evaluateJavaScript("window.opener !== null")
        XCTAssertEqual(stillConnected as? Bool, true)
        _ = try await popupPage.webView.evaluateJavaScript("window.close();")
        for _ in 0..<200 where !closedPageIDs.contains(popupPage.corePage.id) {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(closedPageIDs.contains(popupPage.corePage.id))
    }

    func testQuickWindowFrameClampsGeometryDefaultsAndConvertsDOMCoordinates() {
        let screen = (
            frame: NSRect(x: 0, y: 0, width: 1440, height: 900),
            visibleFrame: NSRect(x: 0, y: 40, width: 1440, height: 830)
        )
        let titleBarChrome: (NSRect) -> NSRect = { rect in
            NSRect(x: rect.minX, y: rect.minY, width: rect.width, height: rect.height + 28)
        }

        let defaultFrame = BrowserMacWindows.popupFrame(
            for: nil,
            sourceFrame: NSRect(x: 200, y: 100, width: 1000, height: 700),
            fallbackScreen: screen,
            screens: [screen],
            frameRectForContentRect: titleBarChrome
        )
        XCTAssertEqual(defaultFrame.width, BrowserMacWindowKind.quickWindowContentSize.width)
        XCTAssertEqual(defaultFrame.height, BrowserMacWindowKind.quickWindowContentSize.height + 28)
        XCTAssertEqual(defaultFrame.midX, 700, accuracy: 0.5)
        XCTAssertEqual(defaultFrame.midY, 450, accuracy: 0.5)

        let domPlaced = BrowserMacWindows.popupFrame(
            for: BrowserQuickWindowGeometry(width: 500, height: 600, x: 100, y: 50),
            sourceFrame: nil,
            fallbackScreen: screen,
            screens: [screen],
            frameRectForContentRect: titleBarChrome
        )
        XCTAssertEqual(domPlaced.size, NSSize(width: 500, height: 628))
        XCTAssertEqual(domPlaced.minX, 100)
        XCTAssertEqual(domPlaced.maxY, 850)

        let oversized = BrowserMacWindows.popupFrame(
            for: BrowserQuickWindowGeometry(width: 5000, height: 5000),
            sourceFrame: nil,
            fallbackScreen: screen,
            screens: [screen],
            frameRectForContentRect: titleBarChrome
        )
        XCTAssertEqual(oversized, screen.visibleFrame)

        let tiny = BrowserMacWindows.popupFrame(
            for: BrowserQuickWindowGeometry(width: 50, height: 50, x: -500, y: -500),
            sourceFrame: nil,
            fallbackScreen: screen,
            screens: [screen],
            frameRectForContentRect: titleBarChrome
        )
        XCTAssertEqual(tiny.width, BrowserMacWindowKind.quickWindowMinimumContentSize.width)
        XCTAssertEqual(tiny.height, BrowserMacWindowKind.quickWindowMinimumContentSize.height + 28)
        XCTAssertEqual(tiny.minX, screen.visibleFrame.minX)
        XCTAssertEqual(tiny.maxY, screen.visibleFrame.maxY)
    }

    // MARK: - Split View presented set

    func testRelockingASpaceHidesEveryCardOfAnOpenSplitWithoutUnloading() throws {
        let groupID = UUID()
        let first = TabState.Seed(
            title: "First secret",
            url: URL(string: "about:blank"),
            placement: .current,
            splitGroupID: groupID
        )
        let second = TabState.Seed(
            title: "Second secret",
            url: URL(string: "about:blank"),
            placement: .current,
            splitGroupID: groupID
        )
        let protectedSpace = makeSpace(
            tabs: [first, second],
            selectedTabID: first.id,
            accessPolicy: .deviceOwnerAuthentication
        )
        let openTab = TabState.Seed(title: "Open", url: nil, placement: .current)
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
            "Locking a Space must take every card away, not just the focused one."
        )
        XCTAssertNil(pool.activeTabID)
        XCTAssertTrue(pool.containsResidentPage(for: first.id))
        XCTAssertTrue(pool.containsResidentPage(for: second.id))
        XCTAssertTrue(pool.containsResidentPage(for: openTab.id))
    }

    // MARK: - Archived tab state

    func testAFreshPoolOnTheSameArchiveRestoresWhatTheOldPoolLeft() async throws {
        let archive = try makeTabStateArchive()
        let url = try XCTUnwrap(URL(string: "https://state.ohm.test/one"))
        let secondURL = try XCTUnwrap(URL(string: "https://state.ohm.test/two"))
        let stateful = TabState.Seed(title: "Stateful", url: nil, placement: .current)
        let space = makeSpace(tabs: [stateful], selectedTabID: stateful.id)
        let firstBrowser = hosting(space)
        let firstLaunch = BrowserPagePool(
            browser: firstBrowser,
            usesEphemeralWebsiteDataStores: false,
            tabStateArchive: archive
        )

        present(firstLaunch, tab: stateful.id, in: space.id)
        let page = try XCTUnwrap(firstLaunch.activePage)
        try await load(url, in: page)
        try await load(secondURL, in: page)
        // What a scene resigning active does, rather than an eviction.
        firstLaunch.archiveResidentTabStates()
        await firstLaunch.flushPendingTabStateWrites()
        let relaunched = try XCTUnwrap(firstBrowser.spaceModel(space.id)).value.seed
        firstLaunch.reconcile(validTabIDs: [])

        let secondLaunch = BrowserPagePool(
            browser: hosting(relaunched),
            usesEphemeralWebsiteDataStores: false,
            tabStateArchive: archive
        )
        present(secondLaunch, tab: stateful.id, in: space.id)
        let restoredPage = try XCTUnwrap(secondLaunch.activePage)

        XCTAssertEqual(restoredPage.webView.url, secondURL)
        XCTAssertEqual(
            restoredPage.webView.backForwardList.backList.map(\.url),
            [url]
        )

        secondLaunch.reconcile(validTabIDs: [])
    }

    func testPrivateBrowsingArchivesNoTabStateEvenWhenGivenAnArchive() async throws {
        let archive = try makeTabStateArchive()
        let url = try XCTUnwrap(URL(string: "https://state.ohm.test/one"))
        let tab = TabState.Seed(title: "Private", url: nil, placement: .current)
        let other = TabState.Seed(title: "Other", url: nil, placement: .current)
        let space = makeSpace(tabs: [tab, other], selectedTabID: tab.id)
        let pool = BrowserPagePool(
            browser: hosting(space),
            workspaceKind: .private,
            tabStateArchive: archive
        )

        present(pool, tab: tab.id, in: space.id)
        try await load(url, in: try XCTUnwrap(pool.activePage))
        present(pool, tab: other.id, in: space.id)
        pool.archiveResidentTabStates()
        await archive.flushPendingWrites()

        XCTAssertNil(
            archive.archivedState(profileID: space.profileID, tabID: tab.id),
            "Private browsing must leave nothing on disk to restore."
        )
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: archive.rootDirectory.path),
            "A private pool must not even create the archive's directory."
        )
    }

    func testDeletingASpaceRemovesItsArchivedTabStates() async throws {
        let archive = try makeTabStateArchive()
        let url = try XCTUnwrap(URL(string: "https://state.ohm.test/one"))
        let tab = TabState.Seed(title: "Deleted", url: nil, placement: .current)
        let space = makeSpace(tabs: [tab], selectedTabID: tab.id)
        let survivingProfileID = UUID()
        let survivingTabID = UUID()
        archive.archive(
            interactionState: Data("other space".utf8),
            url: url,
            history: nil,
            profileID: survivingProfileID,
            tabID: survivingTabID
        )
        let pool = BrowserPagePool(
            browser: hosting(space, on: .hostingPages(profileStores: RecordingWebsiteDataStoreRemover())),
            usesEphemeralWebsiteDataStores: false,
            tabStateArchive: archive
        )

        present(pool, tab: tab.id, in: space.id)
        try await load(url, in: try XCTUnwrap(pool.activePage))
        pool.unloadPage(for: tab.id)
        await archive.flushPendingWrites()
        XCTAssertNotNil(
            archive.archivedState(profileID: space.profileID, tabID: tab.id)
        )

        try await pool.deleteData(for: .erasing(space))
        await archive.flushPendingWrites()

        XCTAssertNil(
            archive.archivedState(profileID: space.profileID, tabID: tab.id),
            "Deleting a Space must take its archived session state with it."
        )
        XCTAssertNotNil(
            archive.archivedState(
                profileID: survivingProfileID,
                tabID: survivingTabID
            ),
            "Space deletion must not reach another Space's state."
        )
    }

    func testRelockingAProtectedSpacePurgesTheStateItsUnloadsLeftBehind() async throws {
        let archive = try makeTabStateArchive()
        let url = try XCTUnwrap(URL(string: "https://state.ohm.test/one"))
        let secret = TabState.Seed(title: "Secret", url: nil, placement: .current)
        let protectedSpace = makeSpace(
            tabs: [secret],
            selectedTabID: secret.id,
            accessPolicy: .deviceOwnerAuthentication
        )
        let openTab = TabState.Seed(title: "Open", url: nil, placement: .current)
        let openSpace = makeSpace(tabs: [openTab], selectedTabID: openTab.id)
        let browser = hosting(openSpace, protectedSpace)
        browser.unlockForTesting(protectedSpace)
        let pool = BrowserPagePool(
            browser: browser,
            usesEphemeralWebsiteDataStores: false,
            tabStateArchive: archive
        )

        present(pool, tab: openTab.id, in: openSpace.id)
        try await load(url, in: try XCTUnwrap(pool.activePage))
        pool.unloadPage(for: openTab.id)
        present(pool, tab: secret.id, in: protectedSpace.id)
        try await load(url, in: try XCTUnwrap(pool.activePage))
        // The unload that leaves the residue: the page is gone from memory
        // long before the Space relocks, and its state is already on disk.
        pool.unloadPage(for: secret.id)
        await archive.flushPendingWrites()
        XCTAssertNotNil(
            archive.archivedState(
                profileID: protectedSpace.profileID,
                tabID: secret.id
            )
        )

        pool.relockProtectedSpace(try XCTUnwrap(pool.browser.spaceModel(protectedSpace.id)))
        await archive.flushPendingWrites()

        XCTAssertNil(
            archive.archivedState(
                profileID: protectedSpace.profileID,
                tabID: secret.id
            ),
            "A relocked Space must leave no page state at rest."
        )
        XCTAssertNotNil(
            archive.archivedState(
                profileID: openSpace.profileID,
                tabID: openTab.id
            ),
            "Relocking one Space must not reach another Space's state."
        )
    }

    /// Loads `url` as a simulated response so a back/forward entry exists without
    /// a network fixture, and waits for WebKit to commit it.
    private func load(_ url: URL, in page: BrowserPage) async throws {
        page.webView.frame = CGRect(x: 0, y: 0, width: 640, height: 480)
        page.webView.loadSimulatedRequest(
            URLRequest(url: url),
            responseHTML: """
                <!doctype html><html><body style="height: 4000px">\(url.path)</body></html>
                """
        )
        for attempt in 0..<200 {
            if page.webView.url == url, !page.webView.isLoading {
                return
            }
            if attempt < 199 {
                try await Task.sleep(for: .milliseconds(20))
            }
        }
        XCTFail("Timed out loading \(url).")
    }

    private func makeTabStateArchive() throws -> BrowserTabStateArchive {
        let root = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("ohm-pool-tab-state-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: root)
        }
        return BrowserTabStateArchive(rootDirectory: root)
    }

    private func makePopupContext(
        workspaceKind: WorkspaceKind = .persistent,
        tabStateArchive: (any BrowserTabStateArchiving)? = nil
    ) throws -> PopupAdoptionContext {
        let openerTab = TabState.Seed(title: "Opener", url: nil, placement: .current)
        let space = makeSpace(tabs: [openerTab], selectedTabID: openerTab.id)
        let store = BrowserStore.hostingPages(
            SessionState.Seed(spaces: [space]), showing: space.id, tabs: fixtureSelections
        )
        let pool = BrowserPagePool(
            browser: store,
            workspaceKind: workspaceKind,
            usesEphemeralWebsiteDataStores: tabStateArchive == nil,
            tabStateArchive: tabStateArchive
        )
        pool.select()
        return PopupAdoptionContext(
            store: store,
            pool: pool,
            opener: try XCTUnwrap(pool.activePage)
        )
    }

    /// A window over a session holding `spaces`, showing the first with the
    /// tab each fixture Space shows, on `core` when another workspace of the
    /// test already hosts pages there.
    private func hosting(_ spaces: SpaceState.Seed..., on core: OhmKernel = .hostingPages()) -> BrowserStore {
        .hostingPages(SessionState.Seed(spaces: spaces), showing: spaces.first?.id, tabs: fixtureSelections, core: core)
    }

    private func makeSpace(
        tabs: [TabState.Seed],
        selectedTabID: UUID,
        accessPolicy: SpaceAccessPolicy = .open
    ) -> SpaceState.Seed {
        showing(
            selectedTabID,
            in: SpaceState.Seed(name: "Test", symbol: "circle", accent: .indigo, tabs: tabs, accessPolicy: accessPolicy)
        )
    }

    /// Which tab each fixture Space shows. Selection is window state, so the
    /// fixtures keep it beside the session rather than inside it.
    private var fixtureSelections: [UUID: UUID] = [:]

    private func showing(_ tabID: UUID, in space: SpaceState.Seed) -> SpaceState.Seed {
        fixtureSelections[space.id] = tabID
        return space
    }

    /// Shows tab `tabID` of Space `spaceID` in `pool`'s window, then presents
    /// what the window shows.
    private func present(_ pool: BrowserPagePool, tab tabID: UUID, in spaceID: UUID, at time: Date = .now) {
        pool.browser.selectSpace(spaceID)
        pool.browser.selectTab(tabID)
        pool.select(at: time)
    }

    /// Shows Space `spaceID` in `pool`'s window on the tab the fixture names
    /// for it, then presents what the window shows.
    private func present(_ pool: BrowserPagePool, showing spaceID: UUID) {
        pool.browser.selectSpace(spaceID)
        if let tabID = fixtureSelections[spaceID] { pool.browser.selectTab(tabID) }
        pool.select()
    }

}

/// One opener page, its pool, and the store that owns their tabs, so popup tests
/// drive the real `WKUIDelegate` entry point instead of the pool's adoption API.
@MainActor
private struct PopupAdoptionContext {
    let store: BrowserStore
    let pool: BrowserPagePool
    let opener: BrowserPage

    /// Hands the opener a configuration copied from its own, which is what WebKit
    /// does before calling `createWebViewWith`.
    func requestPopup(url: URL?, navigationType: WKNavigationType) -> WKWebView? {
        try? opener.requestTestPopup(url: url, navigationType: navigationType)
    }
}

@MainActor
extension BrowserPage {
    /// Drives the real `WKUIDelegate` entry point with the configuration WebKit
    /// would copy from this opener.
    func requestTestPopup(
        url: URL?,
        navigationType: WKNavigationType,
        windowFeatures: WKWindowFeatures = WKWindowFeatures()
    ) throws -> WKWebView? {
        let configuration = try XCTUnwrap(
            webView.configuration.copy() as? WKWebViewConfiguration
        )
        return webView(
            webView,
            createWebViewWith: configuration,
            for: StubPopupNavigationAction(
                url: url,
                navigationType: navigationType
            ),
            windowFeatures: windowFeatures
        )
    }
}

private final class StubPopupWindowFeatures: WKWindowFeatures {
    private let stubWidth: NSNumber?
    private let stubHeight: NSNumber?
    private let stubX: NSNumber?
    private let stubY: NSNumber?
    private let stubToolbarsVisibility: NSNumber?

    init(
        width: Double? = nil,
        height: Double? = nil,
        x: Double? = nil,
        y: Double? = nil,
        toolbarsVisibility: Bool? = nil
    ) {
        stubWidth = width.map(NSNumber.init(value:))
        stubHeight = height.map(NSNumber.init(value:))
        stubX = x.map(NSNumber.init(value:))
        stubY = y.map(NSNumber.init(value:))
        stubToolbarsVisibility = toolbarsVisibility.map(NSNumber.init(value:))
        super.init()
    }

    // The empty superclass instance reports a non-popup even when these
    // public features request one. Exercise the public feature fallback here.
    override func responds(to selector: Selector!) -> Bool {
        if selector == NSSelectorFromString("_wantsPopup") { return false }
        return super.responds(to: selector)
    }

    override var width: NSNumber? { stubWidth }
    override var height: NSNumber? { stubHeight }
    override var x: NSNumber? { stubX }
    override var y: NSNumber? { stubY }
    override var toolbarsVisibility: NSNumber? { stubToolbarsVisibility }
}

/// WebKit never lets an app build a real `WKNavigationAction`, so popup tests
/// stand in for the one WebKit hands to `createWebViewWith`: no target frame and
/// a navigation type that selects the popup trigger under test.
final class StubPopupNavigationAction: WKNavigationAction,
    BrowserNavigationActionSourceOriginProviding
{
    private let stubRequest: URLRequest
    private let stubNavigationType: WKNavigationType
    private let stubModifierFlags: NSEvent.ModifierFlags

    init(url: URL?, navigationType: WKNavigationType, modifierFlags: NSEvent.ModifierFlags = []) {
        // `window.open()` without a destination reaches WebKit as a request
        // without a URL, which a stub can only reproduce by clearing it.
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
    var browserSourceOrigin: SiteOrigin? { nil }
}

@MainActor
private final class RecordingWebsiteDataStoreRemover:
    BrowserEngineProfileRemoving
{
    private(set) var removedProfileIDs: [UUID] = []

    func removeProfile(_ profileID: UUID, ephemeral: Bool) async throws {
        removedProfileIDs.append(profileID)
    }
}

private final class PagePoolAuthenticationChallengeSenderStub:
    NSObject,
    URLAuthenticationChallengeSender
{
    func use(_ credential: URLCredential, for challenge: URLAuthenticationChallenge) {}
    func continueWithoutCredential(for challenge: URLAuthenticationChallenge) {}
    func cancel(_ challenge: URLAuthenticationChallenge) {}
    func performDefaultHandling(for challenge: URLAuthenticationChallenge) {}
    func rejectProtectionSpaceAndContinue(with challenge: URLAuthenticationChallenge) {}
}

extension SpaceState.Seed {
}
