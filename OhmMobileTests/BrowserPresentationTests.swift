import XCTest

@testable import OhmMobile

/// The transitions of `BrowserPresentation` that would break without anyone
/// noticing: whose chat shows where, what a lock leaves readable, and how
/// often a tap sends.
final class BrowserPresentationTests: XCTestCase {
    private let work = UUID(fixed: 1)
    private let home = UUID(fixed: 2)
    private let tab = UUID(fixed: 3)
    private let chat = UUID(fixed: 4)

    // MARK: - Spaces

    func testEachSpaceKeepsItsOwnChatAndItsPage() {
        var window = browsing(in: work)
        run(&window, .goTo(.new, about: tab))
        run(&window, .started(threadID: chat))

        run(&window, .moved(to: place(home)))
        XCTAssertNil(window.threadID)
        XCTAssertNil(window.conversation?.pageTabID)

        run(&window, .moved(to: place(work)))
        XCTAssertEqual(window.threadID, chat)
        XCTAssertEqual(window.conversation?.begunID, chat)
        XCTAssertEqual(window.conversation?.pageTabID, tab, "The chat stays on the page it began on.")
        run(&window, .goTo(.new))
        XCTAssertNil(window.conversation?.begunID)
        XCTAssertNil(window.conversation?.pageTabID)
    }

    func testLockedSpaceShowsAndTakesNothingUntilItUnlocks() {
        var window = browsing(in: work)
        run(&window, .goTo(.chat(chat)))
        run(&window, .search(address: "", inNewTab: false))
        run(&window, .moved(to: place(work, isLocked: true)))

        let events: [BrowserPresentation.Event] = [
            .search(address: "", inNewTab: false), .present(.history), .present(.downloads), .goTo(.new, about: tab),
            .send(id: UUID(), text: "private words", isReady: true, steers: false), .promptWantsFocus(true),
            .findChanged(isPresented: true), .close,
        ]
        for event in events {
            XCTAssertEqual(window.send(event), [], "\(event)")
            XCTAssertNil(window.conversation, "\(event)")
            XCTAssertFalse(window.promptWantsFocus, "\(event)")
            assertBrowsing(window)
        }

        run(&window, .moved(to: place(work)))
        assertBrowsing(window)
        XCTAssertEqual(window.threadID, chat)
    }

    // MARK: - Words

    func testUnfinishedSearchComesBackOnlyWhereThereIsNoAddress() {
        var window = browsing(in: work)
        run(&window, .search(address: "https://example.com", inNewTab: false))
        XCTAssertEqual(window.search?.selectsAddress, true)
        run(&window, .typedSearch("another"))
        run(&window, .close)
        run(&window, .search(address: "", inNewTab: false))
        XCTAssertEqual(window.search?.text, "")
        run(&window, .typedSearch("half a thou"))
        run(&window, .close)
        run(&window, .search(address: "", inNewTab: false))
        XCTAssertEqual(window.search?.text, "half a thou")

        XCTAssertEqual(window.send(.submit), [.open("half a thou", inNewTab: false)])
        run(&window, .opened)
        run(&window, .search(address: "", inNewTab: false))
        XCTAssertEqual(window.search?.text, "")
    }

    // MARK: - Sending

    func testOneTapSendsOnceToTheSpaceItWasWrittenIn() throws {
        var window = browsing(in: work)
        XCTAssertEqual(window.send(.send(id: UUID(), text: "summarize", isReady: false, steers: false)), [])
        XCTAssertEqual(window.send(.send(id: UUID(), text: " ", isReady: true, steers: false)), [])

        let id = UUID()
        let effects = window.send(.send(id: id, text: "summarize ", isReady: true, steers: false))
        guard case .ask(let prompt) = try XCTUnwrap(effects.first)
        else { return XCTFail("Send hands over the prompt.") }
        XCTAssertEqual(prompt.text, "summarize")
        XCTAssertEqual(prompt.spaceID, work)
        XCTAssertEqual(window.send(.send(id: UUID(), text: "summarize", isReady: true, steers: false)), [])

        run(&window, .moved(to: place(home)))
        run(&window, .accepted(id, threadID: chat))
        XCTAssertNil(window.threadID, "The chat it began is the other Space's.")
        run(&window, .moved(to: place(work)))
        XCTAssertEqual(window.threadID, chat)
        XCTAssertFalse(window.send(.send(id: UUID(), text: "go on", isReady: true, steers: false)).isEmpty)
    }

    // MARK: - Sheets

    func testALateDismissalLeavesTheSheetThatReplacedItUp() {
        var window = browsing(in: work)
        run(&window, .present(.downloads))
        run(&window, .present(.history))
        run(&window, .dismissed(.downloads))
        XCTAssertEqual(window.sheet, .history)
        run(&window, .dismissed(.history))
        assertBrowsing(window)
    }

    // MARK: - Actions - Fixtures

    private func place(_ space: UUID, isLocked: Bool = false) -> BrowserPresentation.Place {
        .init(spaceID: space, tabID: tab, isLocked: isLocked)
    }

    private func browsing(in space: UUID) -> BrowserPresentation {
        var window = BrowserPresentation()
        run(&window, .moved(to: place(space)))
        return window
    }

    /// The page with nothing over it.
    private func assertBrowsing(_ window: BrowserPresentation, line: UInt = #line) {
        XCTAssertEqual(window.layer, .none, line: line)
        XCTAssertNil(window.modal, line: line)
    }

    private func run(_ window: inout BrowserPresentation, _ event: BrowserPresentation.Event) {
        _ = window.send(event)
    }
}
