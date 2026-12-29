import XCTest

@testable import OhmMobile

@MainActor
final class OrbitIPadToolbarArrangementTests: XCTestCase {
    private func makeArrangement(
        order: [String]? = nil,
        hidden: [String]? = nil
    ) throws -> (OrbitIPadToolbarArrangement, UserDefaults) {
        let name = "ipad.toolbar.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        addTeardownBlock { defaults.removePersistentDomain(forName: name) }
        if let order { defaults.set(order, forKey: "orbit.ipad.toolbar.order") }
        if let hidden { defaults.set(hidden, forKey: "orbit.ipad.toolbar.hiddenItems") }
        return (OrbitIPadToolbarArrangement(defaults: defaults), defaults)
    }

    func testPersistsOrderAndHiddenAndIgnoresUnknownItems() throws {
        let (arrangement, defaults) = try makeArrangement(
            order: ["share", "unknown.item", "ask", "reader", "share", "newTab"],
            hidden: ["spaces", "downloads", "adBlocker", "nonexistent"])

        XCTAssertEqual(arrangement.toolbarItems(pinnedExtensionIDs: []), ["share", "reader", "newTab"])
        XCTAssertEqual(arrangement.moreBuiltInItems(), [.spaces, .downloads, .adBlocker])

        let reloaded = OrbitIPadToolbarArrangement(defaults: defaults)
        XCTAssertEqual(reloaded.toolbarItems(pinnedExtensionIDs: []), ["share", "reader", "newTab"])

        reloaded.keep(["reader", "share"], visibleExtensionIDs: [])
        let persisted = OrbitIPadToolbarArrangement(defaults: defaults)
        XCTAssertEqual(persisted.toolbarItems(pinnedExtensionIDs: []), ["reader", "share"])
        XCTAssertTrue(persisted.hiddenItems.contains("newTab"))

        persisted.reset()
        XCTAssertEqual(
            OrbitIPadToolbarArrangement(defaults: defaults).toolbarItems(pinnedExtensionIDs: []),
            OrbitIPadToolbarArrangement.defaultOrder)
    }

    func testExtensionsKeepSavedPositionsAndNewOnesAppearBeforeClosingItems() throws {
        let (arrangement, defaults) = try makeArrangement(
            order: ["extension.a", "extension.b", "newTab", "spaces"],
            hidden: ["share", "downloads", "adBlocker", "reader"])

        XCTAssertEqual(
            arrangement.toolbarItems(pinnedExtensionIDs: ["a", "newExt"]),
            ["extension.a", "extension.newExt", "newTab", "spaces"])

        // Editing while only "b" and "newExt" are visible keeps "a"'s saved slot.
        arrangement.keep(
            ["extension.newExt", "extension.b", "newTab", "spaces"], visibleExtensionIDs: ["b", "newExt"])
        let reloaded = OrbitIPadToolbarArrangement(defaults: defaults)
        XCTAssertEqual(
            reloaded.toolbarItems(pinnedExtensionIDs: ["a", "b", "newExt"]),
            ["extension.a", "extension.newExt", "extension.b", "newTab", "spaces"])
    }
}
