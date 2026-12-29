import Foundation
import Synchronization
import XCTest

@testable import Ohm

@MainActor
final class BrowserIdleObservationTests: XCTestCase {
    // MARK: - Unrelated Tab Invalidation

    func testUnrelatedTabFaviconTitleAndProgressDoNotInvalidateOtherTabObservers() throws {
        let firstTabID = UUID()
        let secondTabID = UUID()
        let space = SpaceState.Seed(
            name: "Work",
            symbol: "circle",
            accent: .indigo,
            tabs: [
                TabState.Seed(
                    id: firstTabID, title: "Alpha", url: URL(string: "https://alpha.example")!, placement: .current),
                TabState.Seed(
                    id: secondTabID, title: "Beta", url: URL(string: "https://beta.example")!, placement: .current),
            ]
        )
        let browser = BrowserStore.hostingPages(SessionState.Seed(spaces: [space]), tabs: [space.id: firstTabID])
        defer { browser.close() }
        let pages = BrowserPagePool(browser: browser, workspaceKind: .persistent, usesEphemeralWebsiteDataStores: true)
        pages.select()
        guard let spaceModel = browser.spaceModel(space.id),
            let firstTab = spaceModel.tabs.model(firstTabID),
            let firstPage = pages.activePage
        else {
            return XCTFail("Expected active tab page.")
        }
        browser.selectTab(secondTabID)
        pages.select()
        guard let secondPage = pages.activePage else {
            return XCTFail("Expected second tab page.")
        }
        browser.selectTab(firstTabID)
        pages.select()

        let state = browser.core.state
        let firstAssignment = BrowserTabRuntimeAssignment(
            tabID: firstTabID, spaceID: space.id, profileID: spaceModel.profileID)

        let invalidations = Mutex(0)
        withObservationTracking {
            _ = state.favicons.icon(of: firstTabID)
            _ = firstTab.shownTitle(in: state)
            _ = firstPage.showsLoading
            _ = pages.mediaSession(matching: firstAssignment)
        } onChange: {
            invalidations.withLock { $0 += 1 }
        }

        // Mutate unrelated tab's favicon, title, and load progress.
        browser.setTabFavicon(Data([0x89, 0x50, 0x4E, 0x47]), iconAccent: nil, for: secondTabID, in: space.id)
        secondPage.estimatedProgress = 0.5
        browser.setTabCustomTitle("Beta Updated", for: secondTabID, in: space.id)
        XCTAssertEqual(
            invalidations.withLock { $0 }, 0, "Unrelated tab updates must not invalidate tab A observers.")

        // Sanity check: mutating tab A's own favicon does invalidate its observer.
        browser.setTabFavicon(Data([0x89, 0x50, 0x4E, 0x47, 0x0D]), iconAccent: nil, for: firstTabID, in: space.id)
        XCTAssertEqual(invalidations.withLock { $0 }, 1, "Tab A favicon update must still invalidate tab A's observer.")
    }

    func testBackgroundTabMetadataDoesNotInvalidateStructuralReconciliationObservation() throws {
        let firstTabID = UUID()
        let secondTabID = UUID()
        let coldTabID = UUID()
        let space = SpaceState.Seed(
            name: "Work",
            symbol: "circle",
            accent: .indigo,
            tabs: [
                TabState.Seed(
                    id: firstTabID, title: "Alpha", url: URL(string: "https://alpha.example")!, placement: .current),
                TabState.Seed(
                    id: secondTabID, title: "Beta", url: URL(string: "https://beta.example")!, placement: .current),
                TabState.Seed(
                    id: coldTabID, title: "Cold", url: URL(string: "https://cold.example")!, placement: .current),
            ]
        )
        let browser = BrowserStore.hostingPages(SessionState.Seed(spaces: [space]), tabs: [space.id: firstTabID])
        defer { browser.close() }
        let pages = BrowserPagePool(browser: browser, workspaceKind: .persistent, usesEphemeralWebsiteDataStores: true)
        pages.select()
        browser.selectTab(secondTabID)
        pages.select()
        browser.selectTab(firstTabID)
        pages.select()

        let structureInvalidations = Mutex(0)
        withObservationTracking {
            BrowserPageReconciliation.observeStructureInputs(of: browser.workspaceModel, host: pages.host)
        } onChange: {
            structureInvalidations.withLock { $0 += 1 }
        }

        let metadataInvalidations = Mutex(0)
        withObservationTracking {
            _ = BrowserPageReconciliation.residentMetadata(
                in: browser.workspaceModel, host: pages.host, images: browser.core.state.favicons)
        } onChange: {
            metadataInvalidations.withLock { $0 += 1 }
        }

        let iconInvalidations = Mutex(0)
        withObservationTracking {
            _ = BrowserPageReconciliation.residentTabIcons(
                in: browser.workspaceModel, host: pages.host, images: browser.core.state.favicons)
        } onChange: {
            iconInvalidations.withLock { $0 += 1 }
        }

        // Updating a non-resident tab's title or favicon must not invalidate any observer.
        browser.setTabCustomTitle("Cold Updated", for: coldTabID, in: space.id)
        browser.setTabFavicon(Data([0x89, 0x50, 0x4E, 0x47, 0x01]), iconAccent: nil, for: coldTabID, in: space.id)
        XCTAssertEqual(structureInvalidations.withLock { $0 }, 0)
        XCTAssertEqual(metadataInvalidations.withLock { $0 }, 0)
        XCTAssertEqual(iconInvalidations.withLock { $0 }, 0)

        // Updating a resident background tab's title or favicon must not invalidate structural reconciliation.
        browser.setTabCustomTitle("Beta Updated", for: secondTabID, in: space.id)
        browser.setTabFavicon(Data([0x89, 0x50, 0x4E, 0x47, 0x02]), iconAccent: nil, for: secondTabID, in: space.id)
        XCTAssertEqual(
            structureInvalidations.withLock { $0 }, 0,
            "Title and favicon changes must not trigger structural reconciliation.")
        XCTAssertEqual(metadataInvalidations.withLock { $0 }, 1)
        XCTAssertEqual(iconInvalidations.withLock { $0 }, 1)

        // Deleting a tab must immediately invalidate structural reconciliation.
        browser.closeTab(coldTabID)
        XCTAssertEqual(structureInvalidations.withLock { $0 }, 1)
    }

    // MARK: - CloudKit Coalescing

    func testCloudSyncRefreshCooldownDropsRapidActivationBursts() async throws {
        let device = try BrowserStoredSessionHarness(seed: SessionState.Seed(spaces: [.blank(number: 1)]))
        let remote = CountingCloudRemoteService(accountState: .available, snapshot: [])
        let factory = CountingCloudTransportFactory()
        let controller = BrowserCloudSyncController(
            core: device.core,
            configuration: BrowserCloudSyncConfiguration(containerIdentifier: "iCloud.com.pauldavis.ohm"),
            remoteService: remote,
            transportFactory: factory,
            refreshCooldown: .seconds(60)
        )

        await controller.start()
        guard let transport = factory.transports.first else {
            return XCTFail("Expected cloud sync transport to start.")
        }

        // Simulate 5 rapid app activations / wake notifications back-to-back.
        for _ in 0..<5 {
            await controller.refresh()
        }
        XCTAssertEqual(transport.syncNowCalls, 1, "Rapid refresh bursts must coalesce behind the cooldown.")

        // What the person changes goes out at once.
        await controller.localChangesDidStage()
        XCTAssertEqual(transport.notifyLocalChangesCalls, 1, "User edits must not be delayed.")
    }

    // MARK: - Local Archive Coalescing

    func testAFileThatChangesAllTheTimeIsStillSaved() async throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "ohm-archive-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let archive = OhmLocalArchive<[String: String]>(url: url)
        for i in 0..<40 {
            archive.writeSoon(["draft": "value-\(i)"])
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path), "New changes must not put off the save.")
        archive.flush()
        XCTAssertEqual(archive.read(), ["draft": "value-39"])
    }

    // MARK: - Idle Window Timers

    func testIdleBrowserWindowKeepsNoRepeatingDisplayLinkOrPollTimers() throws {
        let browser = BrowserStore.hostingPages(.preview)
        defer { browser.close() }
        let pages = BrowserPagePool(browser: browser, workspaceKind: .persistent, usesEphemeralWebsiteDataStores: true)
        pages.select()
        guard let page = pages.activePage else {
            return XCTFail("Expected active page.")
        }
        // Assert no idle host-level display link or live polling task exists on a settled page.
        XCTAssertNil(page.noteFollowing)
        XCTAssertNil(page.enginePlacement)
        let host = BrowserWebHostView()
        XCTAssertFalse(host.hasActiveReplacementDisplayLink)
    }
}

private actor CountingCloudRemoteService: BrowserCloudSyncRemoteService {
    let state: CloudAccountState
    let snapshot: [SyncRecord]

    init(accountState: CloudAccountState, snapshot: [SyncRecord]) {
        self.state = accountState
        self.snapshot = snapshot
    }

    func hasRequiredEntitlement() -> Bool { true }
    func accountState() async throws -> CloudAccountState { state }
    func loadSnapshot() async throws -> [SyncRecord] { snapshot }
    nonisolated func message(for error: any Error) -> String { error.localizedDescription }
}

@MainActor
private final class CountingCloudTransport: BrowserCloudSyncTransport {
    private(set) var startCalls = 0
    private(set) var syncNowCalls = 0
    private(set) var notifyLocalChangesCalls = 0

    func start() async { startCalls += 1 }
    func stop() async {}
    func syncNow() async throws { syncNowCalls += 1 }
    func pullFromICloud() async throws -> Int { 0 }
    func notifyLocalChanges() async { notifyLocalChangesCalls += 1 }
}

@MainActor
private final class CountingCloudTransportFactory: BrowserCloudSyncTransportFactory {
    private(set) var transports: [CountingCloudTransport] = []

    func makeTransport(
        statusHandler: @escaping @Sendable (BrowserCloudSyncStatus) async -> Void,
        activityHandler: @escaping @Sendable (BrowserCloudSyncActivity) async -> Void
    ) throws -> any BrowserCloudSyncTransport {
        let transport = CountingCloudTransport()
        transports.append(transport)
        return transport
    }
}
