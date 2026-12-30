import XCTest

@testable import Ohm

/// An open menu outlives what it was made for: the window can go to another Space, and a Space can lock or join
/// another's profile, before the person chooses an item.
@MainActor
final class OrbitTabMenuActionsTests: XCTestCase {
    // MARK: - Variables

    private let tab = TabState.Seed(title: "Tab", url: URL(string: "https://tab.example"), placement: .current)
    private let other = TabState.Seed(title: "Other", url: URL(string: "https://other.example"), placement: .current)

    // MARK: - Tests

    func testAMenuWorksWhileItsTabIsShown() async throws {
        let (model, source, destination) = try await makeModel()
        let menu = try menu(in: model, of: source)

        menu.pin.perform()
        XCTAssertEqual(source.shownTab(tab.id)?.placement, .pinned)
        menu.pin.perform()
        try XCTUnwrap(menu.moveToSpace?.children.first).perform()
        XCTAssertNil(source.shownTab(tab.id))
        XCTAssertNotNil(destination.shownTab(tab.id))
    }

    func testAMenuDoesNothingOnceItsSpaceLocks() async throws {
        let (model, source, destination) = try await makeModel()
        let items = try items(of: menu(in: model, of: source))
        model.spaceAccess.lock(source.id)
        XCTAssertTrue(model.spaceAccess.isLocked(source))
        try assertNothingHappens(items, source, destination)
    }

    func testAMenuDoesNothingOnceTheWindowShowsAnotherSpace() async throws {
        let (model, source, destination) = try await makeModel()
        let items = try items(of: menu(in: model, of: source))
        model.browser.selectSpace(destination.id)
        try assertNothingHappens(items, source, destination)
    }

    func testAMenuDoesNothingOnceItsSpaceTakesAnotherProfile() async throws {
        let (model, source, destination) = try await makeModel()
        let items = try items(of: menu(in: model, of: source))
        let profileID = source.profileID
        try model.browser.core.send(
            JoinSpace(
                workspaceID: model.browser.family.workspaceID, spaceID: source.id, groupSpaceID: destination.id))
        XCTAssertNotEqual(source.profileID, profileID)
        XCTAssertEqual(model.browser.shownSpace?.id, source.id)
        try assertNothingHappens(items, source, destination)
    }

    func testATabStaysWhereItIsOnceItsDestinationLocks() async throws {
        let (model, source, destination) = try await makeModel()
        let move = try XCTUnwrap(menu(in: model, of: source).moveToSpace?.children.first)
        model.spaceAccess.lock(destination.id)
        XCTAssertTrue(model.spaceAccess.isLocked(destination))
        try assertNothingHappens([move], source, destination)
    }

    func testAPageMenuActsOnlyOnTheTabItWasMadeFor() async throws {
        let (model, source, destination) = try await makeModel()
        let menu = BrowserPageMenuTarget(model: model)
        XCTAssertTrue(menu.isCurrent)

        let added = try XCTUnwrap(
            model.browser.openNewTab(url: XCTUnwrap(URL(string: "https://new.example")), in: source.id))
        model.browser.selectTab(added)
        XCTAssertFalse(menu.isCurrent)
        model.browser.selectTab(tab.id)
        XCTAssertTrue(menu.isCurrent)

        model.browser.selectSpace(destination.id)
        menu.run { XCTFail("The window shows another Space") }
        model.browser.selectSpace(source.id)
        model.spaceAccess.lock(source.id)
        menu.run { XCTFail("The Space is locked") }
    }

    func testAPageMenuWithoutATabStaysWithItsSpace() async throws {
        let (model, source, destination) = try await makeModel()
        for (space, shown) in [(destination, other), (source, tab)] {
            model.browser.selectSpace(space.id)
            XCTAssertTrue(model.browser.closeTab(shown.id, in: space.id))
        }
        let menu = BrowserPageMenuTarget(model: model)
        XCTAssertNil(model.browser.shownTabAssignment)
        XCTAssertTrue(menu.isCurrent)

        model.browser.selectSpace(destination.id)
        XCTAssertNil(model.browser.shownTabAssignment)
        menu.run { XCTFail("The window shows another Space") }
        model.browser.selectSpace(source.id)
        XCTAssertTrue(menu.isCurrent)
    }

    // MARK: - Actions - Fixtures

    /// A window at the first of two Spaces, both unlocked by their owner.
    private func makeModel() async throws -> (BrowserRootModel, source: SpaceModel, destination: SpaceModel) {
        let spaces = [("Work", tab), ("Home", other)].map { name, tab in
            SpaceState.Seed(
                name: name, symbol: "circle", accent: .indigo, folders: [], tabs: [tab],
                accessPolicy: .deviceOwnerAuthentication)
        }
        let browser = BrowserStore.hostingPages(SessionState.Seed(spaces: spaces))
        let access = BrowserSpaceAccessController(core: browser.core, authenticator: DeviceOwner())
        for space in browser.spaceModels {
            let unlocked = await access.unlock(space)
            XCTAssertTrue(unlocked)
        }
        browser.selectSpace(spaces[0].id)
        let model = BrowserRootModel(
            browser: browser, pages: BrowserPagePool(browser: browser), chrome: BrowserChromeState(),
            spaceAccess: access, windowState: nil, startupBehavior: .lastActiveTab)
        return (
            model, try XCTUnwrap(browser.spaceModel(spaces[0].id)), try XCTUnwrap(browser.spaceModel(spaces[1].id))
        )
    }

    private func menu(in model: BrowserRootModel, of space: SpaceModel) throws -> OrbitTabMenuActions<BrowserRootModel>
    {
        OrbitTabMenuActions(tab: try XCTUnwrap(space.shownTab(tab.id)), space: space, model: model)
    }

    private func items(of menu: OrbitTabMenuActions<BrowserRootModel>) throws -> [OrbitTabMenuItem] {
        [menu.duplicate, menu.pin, try XCTUnwrap(menu.moveToSpace?.children.first)]
    }

    private func assertNothingHappens(
        _ items: [OrbitTabMenuItem], _ source: SpaceModel, _ destination: SpaceModel, line: UInt = #line
    ) throws {
        for item in items {
            item.perform()
            XCTAssertEqual(source.tabs.models.map(\.id), [tab.id], item.title, line: line)
            XCTAssertEqual(source.tabs.models.map(\.placement), [.current], item.title, line: line)
            XCTAssertEqual(destination.tabs.models.map(\.id), [other.id], item.title, line: line)
        }
    }
}
