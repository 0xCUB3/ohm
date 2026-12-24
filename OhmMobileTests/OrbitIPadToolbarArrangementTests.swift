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
            order: ["share", "unknown.item", "reader", "share", "newTab", "ask"],
            hidden: ["spaces", "downloads", "adBlocker", "nonexistent"])

        XCTAssertEqual(arrangement.toolbarItems(pinnedExtensionIDs: []), ["share", "reader", "newTab", "ask"])
        XCTAssertEqual(arrangement.moreBuiltInItems(), [.spaces, .downloads, .adBlocker])

        let reloaded = OrbitIPadToolbarArrangement(defaults: defaults)
        XCTAssertEqual(reloaded.toolbarItems(pinnedExtensionIDs: []), ["share", "reader", "newTab", "ask"])

        reloaded.keep(["reader", "ask", "share"], visibleExtensionIDs: [])
        let persisted = OrbitIPadToolbarArrangement(defaults: defaults)
        XCTAssertEqual(persisted.toolbarItems(pinnedExtensionIDs: []), ["reader", "ask", "share"])
        XCTAssertTrue(persisted.hiddenItems.contains("newTab"))

        persisted.reset()
        XCTAssertEqual(
            OrbitIPadToolbarArrangement(defaults: defaults).toolbarItems(pinnedExtensionIDs: []),
            OrbitIPadToolbarArrangement.defaultOrder)
    }

    func testExtensionsKeepSavedPositionsAndNewOnesAppearBeforeClosingItems() throws {
        let (arrangement, defaults) = try makeArrangement(
            order: ["extension.a", "ask", "extension.b", "newTab", "spaces"],
            hidden: ["share", "downloads", "adBlocker", "reader"])

        XCTAssertEqual(
            arrangement.toolbarItems(pinnedExtensionIDs: ["a", "newExt"]),
            ["extension.a", "extension.newExt", "ask", "newTab", "spaces"])

        // Editing while only "b" and "newExt" are visible keeps "a"'s saved slot.
        arrangement.keep(
            ["extension.newExt", "ask", "extension.b", "newTab", "spaces"], visibleExtensionIDs: ["b", "newExt"])
        let reloaded = OrbitIPadToolbarArrangement(defaults: defaults)
        XCTAssertEqual(
            reloaded.toolbarItems(pinnedExtensionIDs: ["a", "b", "newExt"]),
            ["extension.a", "extension.newExt", "ask", "extension.b", "newTab", "spaces"])
    }

    func testOverflowMovesExcessItemsLastFirst() {
        let items = ["extension.a", "extension.b", "extension.c", "ask", "newTab", "spaces"]
        let narrow = OrbitIPadToolbarArrangement.layout(
            items: items,
            totalWidth: 768,
            leadingWidth: 164,
            itemWidth: 40,
            overflowWidth: 40,
            groupPadding: 12,
            preferredPrincipalWidth: 360,
            minPrincipalWidth: 200)
        XCTAssertEqual(narrow.shown + narrow.overflow, items)
        XCTAssertFalse(narrow.overflow.isEmpty)
        XCTAssertEqual(narrow.overflow.last, "spaces")
        XCTAssertLessThanOrEqual(narrow.trailingWidth, (768 - 360) / 2)

        let wide = OrbitIPadToolbarArrangement.layout(
            items: items,
            totalWidth: 1194,
            leadingWidth: 164,
            itemWidth: 40,
            overflowWidth: 40,
            groupPadding: 12,
            preferredPrincipalWidth: 360,
            minPrincipalWidth: 200)
        XCTAssertEqual(wide.shown, items)
        XCTAssertTrue(wide.overflow.isEmpty)
    }
}
