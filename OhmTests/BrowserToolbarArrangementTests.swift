import AppKit
import XCTest

@testable import Ohm

@MainActor
final class BrowserToolbarArrangementTests: XCTestCase {
    private let space = NSToolbarItem.Identifier.space.rawValue
    private let flexible = NSToolbarItem.Identifier.flexibleSpace.rawValue
    private let divider = NSToolbarItem.Identifier.inspectorTrackingSeparator.rawValue

    private func arrangement(order: [String]?, hidden: [String] = []) throws -> (
        BrowserToolbarArrangement, UserDefaults
    ) {
        let name = "toolbar.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        addTeardownBlock { defaults.removePersistentDomain(forName: name) }
        defaults.set(order, forKey: "ohm.toolbar.order")
        defaults.set(hidden, forKey: "ohm.toolbar.hiddenItems")
        return (BrowserToolbarArrangement(defaults: defaults), defaults)
    }

    /// What an earlier Ohm kept still holds: its order and spaces, what the person took out, and nothing of Ask's.
    func testAnArrangementKeptByAnEarlierVersionHolds() throws {
        let (kept, _) = try arrangement(
            order: [
                "blocking", flexible, "history", "location", space, "newTab", "share", divider, "ask.history", "ask",
                "share", "unknown",
            ], hidden: ["sidebar", "spaces", "share", "downloads", "activity"])
        XCTAssertEqual(
            kept.items(showing: []), ["blocking", flexible, "history", "location", space, "askTab", "newTab", "ask"])
        let (untouched, _) = try arrangement(order: nil, hidden: ["share"])
        XCTAssertEqual(untouched.items(showing: []), BrowserToolbarArrangement.initial.filter { $0 != "share" })
    }

    /// Each window shows its own Space's icons, and arranging one leaves the places of the others'.
    func testExtensionIconsKeepTheirPlaces() throws {
        let (shared, defaults) = try arrangement(
            order: ["extension.a", "location", "extension.b", "share", "newTab"],
            hidden: ["sidebar", "spaces", "history", "blocking", "downloads", "activity", "askTab", "ask"])
        XCTAssertEqual(
            shared.items(showing: ["extension.b", "extension.new"]),
            ["location", "extension.b", "extension.new", "share", "newTab"])
        shared.keep(["newTab", "location", "extension.new", "extension.b"])
        XCTAssertEqual(shared.items(showing: []), ["newTab", "location"])
        XCTAssertEqual(
            shared.items(showing: ["extension.a", "extension.b", "extension.new"]),
            ["extension.a", "newTab", "location", "extension.new", "extension.b"])
        XCTAssertEqual(
            BrowserToolbarArrangement(defaults: defaults).items(showing: ["extension.a"]),
            ["extension.a", "newTab", "location"])
    }

    /// Ask's part of the toolbar never becomes part of the person's order, whatever they do while it is open.
    func testAskLeavesTheOrderAlone() {
        let order = ["history", flexible, "location", flexible, "ask", space, "share", "newTab"]
        let open = BrowserToolbarArrangement.dividing(order, room: true)
        XCTAssertEqual(
            open,
            [
                "history", flexible, "location", flexible, space, "share", "newTab", divider, "ask.history", "ask.new",
                "ask.more", flexible, "ask",
            ])
        XCTAssertEqual(BrowserToolbarArrangement.items(in: open, keeping: order), order)
        XCTAssertEqual(
            BrowserToolbarArrangement.items(in: open.filter { $0 != "history" }, keeping: order),
            order.filter { $0 != "history" })
        var moved = open.filter { $0 != "share" }
        moved.insert("share", at: 0)
        XCTAssertEqual(
            BrowserToolbarArrangement.items(in: moved, keeping: order),
            ["share", "history", flexible, "location", flexible, "ask", space, "newTab"])
        XCTAssertEqual(
            BrowserToolbarArrangement.items(in: open.dropLast(), keeping: order), order.filter { $0 != "ask" })
        XCTAssertEqual(
            BrowserToolbarArrangement.dividing(["location", "share"], room: false), ["location", "share", divider])
    }
}
