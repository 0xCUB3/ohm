import XCTest

@testable import Ohm

/// Every command the core names runs in the Mac shell.
@MainActor
final class BrowserCommandCoverageTests: XCTestCase {
    func testEveryCommandTheCoreNamesRunsInTheMacShell() {
        let missing = ShortcutCommand.all.filter { BrowserMacCommand.of($0) == nil }.map(\.name)
        XCTAssertEqual(missing, [])
    }
}
