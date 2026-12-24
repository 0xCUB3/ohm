import XCTest

@testable import Ohm

/// Every command the core offers a Mac runs in the Mac shell.
@MainActor
final class BrowserCommandCoverageTests: XCTestCase {
    func testEveryCommandTheCoreOffersAMacRunsInTheMacShell() {
        let missing = ShortcutCommand.all.filter { BrowserMacCommand.of($0) == nil }.map(\.name)
        // Only Windows offers these.
        XCTAssertEqual(missing, ["newQuickWindow", "toggleDeveloperToolbar"])
    }
}
