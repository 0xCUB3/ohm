import XCTest

@testable import Ohm

/// Every command the core offers a Mac runs in the Mac shell.
@MainActor
final class BrowserCommandCoverageTests: XCTestCase {
    func testEveryCommandTheCoreOffersAMacRunsInTheMacShell() {
        let missing = ShortcutCommand.all.filter { BrowserMacCommand.of($0) == nil }.map(\.name)
        // Only Windows offers this.
        XCTAssertEqual(missing, ["toggleDeveloperToolbar"])
    }

    /// A window with its tabs at the top never opens the vertical tabs beside them, even one restored with them open.
    func testOnlyVerticalTabsOpenTheWindowsSidebar() {
        let chrome = BrowserChromeState(sidebarIsPresented: true)
        XCTAssertEqual(chrome.showsSidebar(in: .vertical, onAgents: false), true)
        for layout in [BrowserTabLayout.compact, .standard] {
            chrome.showsChatList = false
            XCTAssertNil(chrome.showsSidebar(in: layout, onAgents: false))
            XCTAssertEqual(chrome.showsSidebar(in: layout, onAgents: true), false)
            chrome.showsChatList = nil
            XCTAssertNil(chrome.showsSidebar(in: layout, onAgents: true))
        }
    }
}
