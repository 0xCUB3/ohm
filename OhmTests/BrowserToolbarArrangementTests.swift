import AppKit
import XCTest

@testable import Ohm

@MainActor
final class BrowserToolbarArrangementTests: XCTestCase {
    /// The kept order holds as items come and go, and what it doesn't know goes before the closing buttons.
    func testTheKeptOrderHoldsAsItemsComeAndGo() {
        let space = NSToolbarItem.Identifier.flexibleSpace.rawValue
        let order = ["sidebar", space, "blocking", "location", space, "extension.a", "share", "newTab"]
        XCTAssertEqual(
            BrowserToolbarArrangement.target(
                for: order,
                holding: [
                    "sidebar", "blocking", space, "location", space, "extension.b", "extension.a", "share", "newTab",
                ]
            ),
            ["sidebar", space, "blocking", "location", space, "extension.a", "extension.b", "share", "newTab"])
        XCTAssertEqual(
            BrowserToolbarArrangement.target(for: order, holding: ["blocking", "location", "newTab"]),
            [space, "blocking", "location", space, "newTab"])
    }
}
