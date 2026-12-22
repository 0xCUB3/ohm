import WebKit
import XCTest

@testable import OhmMobile

@MainActor
final class MobileBrowserRootModelTests: XCTestCase {
    func testLockImmediatelyRevokesRetainedPageActionsBeforeReconciliation() async throws {
        var space = makeSpace(index: 52)
        space.settings.accessPolicy = .deviceOwnerAuthentication
        let access = BrowserSpaceAccessController(authenticator: MobileRootDeviceAuthenticator())
        let fixture = makeFixture(
            spaces: [space], selectedSpaceID: space.id,
            startupBehavior: .lastActiveTab, spaceAccess: access
        )
        let unlocked = await access.unlock(try XCTUnwrap(fixture.browser.spaceModel(space.id)))
        XCTAssertTrue(unlocked)
        fixture.model.presentationChanged(to: .regular)
        await fixture.model.prepareBrowser()
        let page = try XCTUnwrap(fixture.model.selectedPage)
        let actions = try XCTUnwrap(fixture.model.selectedPageActions)
        XCTAssertTrue(actions.isAvailable)
        let session = fixture.browser.sessionSeed

        access.lock(space.id)
        actions.presentFind()
        fixture.model.synchronizePageMetadata()

        XCTAssertTrue(fixture.pages.activePage === page)
        XCTAssertNil(fixture.model.selectedPage)
        XCTAssertFalse(actions.isAvailable)
        XCTAssertNil(actions.pageAssignment)
        XCTAssertNil(actions.activeURL)
        XCTAssertFalse(page.find.isPresented)
        XCTAssertEqual(fixture.browser.sessionSeed, session)

        let unlockedAgain = await access.unlock(try XCTUnwrap(fixture.browser.spaceModel(space.id)))
        XCTAssertTrue(unlockedAgain)
        XCTAssertTrue(actions.isAvailable)
        XCTAssertTrue(actions.activePage === page)
    }

    func testSettingsNameNoSiteALockedSpacePaused() async throws {
        let open = makeSpace(index: 53)
        var locked = makeSpace(index: 54)
        locked.settings.accessPolicy = .deviceOwnerAuthentication
        let access = BrowserSpaceAccessController(authenticator: MobileRootDeviceAuthenticator())
        let browser = makeFixture(
            spaces: [open, locked], selectedSpaceID: open.id, startupBehavior: .lastActiveTab, spaceAccess: access
        ).browser
        let unlocked = await access.unlock(try XCTUnwrap(browser.spaceModel(locked.id)))
        XCTAssertTrue(unlocked)
        for (space, host) in [(open.id, "open.example"), (locked.id, "locked.example")] {
            let origin = try XCTUnwrap(SiteOrigin(domainInput: host))
            try browser.core.send(SetSiteContentBlocking(spaceID: space, origin: origin, blocks: false))
        }
        let paused = { OrbitAdBlockerSettingsPane.pausedSites(of: browser, access: access).map(\.origin.host) }
        XCTAssertEqual(Set(paused()), ["open.example", "locked.example"])

        access.lock(locked.id)

        XCTAssertEqual(paused(), ["open.example"])
    }

    func testTabSearchAndAskNameNoTabOfALockedOrOtherSpace() async throws {
        var space = makeSpace(index: 55)
        space.settings.accessPolicy = .deviceOwnerAuthentication
        var other = makeSpace(index: 56)
        space.tabs = [
            .init(
                id: UUID(fixed: 551), title: "Tides", url: URL(string: "https://tides.example/today"),
                placement: .current)
        ]
        other.tabs = [
            .init(
                id: UUID(fixed: 561), title: "Tides", url: URL(string: "https://tides.example/elsewhere"),
                placement: .current)
        ]
        let access = BrowserSpaceAccessController(authenticator: MobileRootDeviceAuthenticator())
        let model = makeFixture(
            spaces: [space, other], selectedSpaceID: space.id, startupBehavior: .lastActiveTab, spaceAccess: access
        ).model
        let mine = try XCTUnwrap(space.tabs.first)
        let theirs = try XCTUnwrap(other.tabs.first)
        let host = try XCTUnwrap(mine.url.flatMap(URL.init(string:))?.host())
        XCTAssertEqual(model.tabs(matching: host).map(\.id), [], "The Space starts locked.")
        XCTAssertEqual(model.tabSources([mine.id]).map(\.id), [])

        let unlocked = await access.unlock(try XCTUnwrap(model.browser.spaceModel(space.id)))
        XCTAssertTrue(unlocked)

        XCTAssertTrue(model.tabs(matching: host).contains { $0.id == mine.id })
        XCTAssertFalse(model.tabs(matching: "http").contains { $0.id == theirs.id })
        XCTAssertEqual(model.tabs(matching: "\(host) no-such-word").map(\.id), [])
        XCTAssertEqual(model.tabSources([mine.id, theirs.id]).map(\.id), [mine.id])

        access.lock(space.id)
        XCTAssertEqual(model.tabs(matching: host).map(\.id), [])
        XCTAssertEqual(model.tabSources([mine.id]).map(\.id), [])
    }

    private func makeFixture(
        spaces: [SpaceState.Seed],
        selectedSpaceID: UUID,
        workspaceKind: WorkspaceKind = .persistent,
        startupBehavior: StartupBehavior,
        spaceAccess: BrowserSpaceAccessController = BrowserSpaceAccessController()
    ) -> MobileBrowserRootFixture {
        let browser = BrowserStore.hostingPages(
            SessionState.Seed(spaces: spaces),
            showing: selectedSpaceID,
            // Every Space shows its first tab, as a window restoring them would.
            tabs: Dictionary(
                uniqueKeysWithValues: spaces.compactMap { space in space.tabs.first.map { (space.id, $0.id) } }),
            workspaceKind: workspaceKind,
            core: .hostingPages(contentRuleLists: EmptyMobileRootContentRuleListProvider())
        )
        let pages = MobileBrowserPageStore(
            browser: browser,
            workspaceKind: workspaceKind,
            usesEphemeralWebsiteDataStores: true
        )
        let navigation = MobileBrowserNavigationState()
        browser.attachSpaceAccess(spaceAccess)
        let model = MobileBrowserRootModel(
            browser: browser,
            pages: pages,
            navigation: navigation,
            spaceAccess: spaceAccess,
            windowState: nil,
            startupBehavior: startupBehavior,
            persistedSidebarWidth: MobileBrowserRootLayout.defaultRegularSidebarWidth
        )
        return MobileBrowserRootFixture(
            browser: browser,
            pages: pages,
            navigation: navigation,
            model: model
        )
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

}

@MainActor
private struct MobileBrowserRootFixture {
    let browser: BrowserStore
    let pages: MobileBrowserPageStore
    let navigation: MobileBrowserNavigationState
    let model: MobileBrowserRootModel
}

@MainActor
private final class EmptyMobileRootContentRuleListProvider:
    BrowserContentRuleListProviding
{
    func balancedRuleLists() async throws -> [WKContentRuleList] { [] }
}

@MainActor
private final class MobileRootDeviceAuthenticator: BrowserDeviceAuthenticating {
    func authenticate(reason: String) async throws -> Bool { true }
}
