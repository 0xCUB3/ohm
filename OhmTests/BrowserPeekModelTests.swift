import WebKit
import XCTest

@testable import Ohm

@MainActor
final class BrowserPeekModelTests: XCTestCase {
    func testCrossSpacePromotionRebuildsUnderTheDestinationProfile() throws {
        let context = try makeContext()
        context.model.preparePage(isActive: true)
        let sourcePage = try XCTUnwrap(context.model.pageLease?.page)

        XCTAssertTrue(
            context.model.promote(
                to: BrowserSpaceRuntimeAssignment(space: context.destination)
            )
        )
        XCTAssertTrue(context.model.wasPromoted)
        XCTAssertNil(context.model.pageLease?.page)
        XCTAssertFalse(context.pages.activePage === sourcePage)
        XCTAssertEqual(
            context.pages.activePage?.profileID,
            context.destination.profileID
        )
    }

    func testPromotedPageStaysLiveWhenItsTabJoinsTheSourcesSplit() throws {
        let context = try makeContext(sourceURL: URL(string: "about:blank"))
        context.model.preparePage(isActive: true)
        let page = try XCTUnwrap(context.model.page)
        let assignment = context.request.assignment

        XCTAssertTrue(context.model.promote(to: assignment))
        let kept = try XCTUnwrap(context.browser.shownTab?.id)
        XCTAssertTrue(
            context.browser.addTabToSplit(
                BrowserTabDragItem(tabID: kept, spaceID: assignment.spaceID, profileID: assignment.profileID),
                joining: context.request.sourceTabID, at: nil))
        context.pages.select()

        XCTAssertEqual(context.browser.shownCards.map(\.id), [context.request.sourceTabID, kept])
        XCTAssertTrue(context.pages.activePage === page)
    }

    func testRelockedSourceRejectsLatePromotionPrepareAndRestore() async throws {
        let context = try makeContext(workspaceKind: .persistent)
        context.model.preparePage(isActive: true)
        let lease = try XCTUnwrap(context.model.pageLease)
        XCTAssertNil(context.browser.setSpaceLock(true, in: context.source.id))
        let lockedSource = try XCTUnwrap(context.browser.spaceModel(context.source.id))

        XCTAssertFalse(
            context.model.promote(
                to: BrowserSpaceRuntimeAssignment(space: context.destination)
            )
        )
        XCTAssertEqual(
            context.browser.spaceModel(context.destination.id)?.tabs.models.count,
            context.destination.tabs.count
        )

        lease.releaseForMemoryPressure()
        context.model.restorePage()
        XCTAssertNil(lease.page)
        XCTAssertNil(context.model.pageLease)
        XCTAssertFalse(context.model.preparePage(isActive: true))
        XCTAssertNil(context.model.pageLease)
        XCTAssertEqual(context.coordinator.peekRequest, context.request)

        let didUnlock = await context.spaceAccess.unlock(lockedSource)
        XCTAssertTrue(didUnlock)
        XCTAssertTrue(context.model.preparePage(isActive: true))
        XCTAssertEqual(
            context.model.pageLease?.assignment,
            BrowserSpaceRuntimeAssignment(space: lockedSource)
        )
    }

    private func makeContext(
        workspaceKind: WorkspaceKind = .private, sourceURL: URL? = nil
    ) throws -> PeekTestContext {
        let source = makeSpace(name: "Source", url: sourceURL)
        let destination = makeSpace(name: "Destination")
        let sourceTabID = try XCTUnwrap(source.tabs.first?.id)
        let browser = BrowserStore(
            seed: SessionState.Seed(spaces: [source, destination]),
            showing: source.id, tabs: [source.id: sourceTabID],
            credentialVault: KeychainCredentialVault.inMemory(),
            workspaceKind: workspaceKind,
            core: .hostingPages()
        )
        let pages = BrowserPagePool(
            browser: browser,
            workspaceKind: workspaceKind,
            usesEphemeralWebsiteDataStores: true
        )
        let request = BrowserPeekRequest(
            url: try XCTUnwrap(URL(string: "about:blank")),
            sourceTabID: sourceTabID,
            sourceTitle: source.settings.name,
            spaceAssignment: BrowserSpaceRuntimeAssignment(space: source),
            trigger: .modifierClick
        )
        let coordinator = BrowserTransientBrowsingCoordinator()
        coordinator.presentPeek(request)
        let spaceAccess = BrowserSpaceAccessController(
            core: browser.core, authenticator: BrowserPreviewAuthenticator(result: true))
        return PeekTestContext(
            source: source,
            destination: destination,
            browser: browser,
            pages: pages,
            coordinator: coordinator,
            request: request,
            spaceAccess: spaceAccess,
            model: BrowserPeekModel(
                request: request,
                browser: browser,
                pages: pages,
                spaceAccess: spaceAccess,
                coordinator: coordinator
            )
        )
    }

    private func makeSpace(name: String, url: URL? = nil) -> SpaceState.Seed {
        let tab = url.map { TabState.Seed(title: name, url: $0, placement: .current) } ?? .startPage()
        return SpaceState.Seed(
            name: name,
            symbol: "circle",
            accent: .indigo,
            folders: [],
            tabs: [tab]
        )
    }

    private struct PeekTestContext {
        let source: SpaceState.Seed
        let destination: SpaceState.Seed
        let browser: BrowserStore
        let pages: BrowserPagePool
        let coordinator: BrowserTransientBrowsingCoordinator
        let request: BrowserPeekRequest
        let spaceAccess: BrowserSpaceAccessController
        let model: BrowserPeekModel
    }
}
