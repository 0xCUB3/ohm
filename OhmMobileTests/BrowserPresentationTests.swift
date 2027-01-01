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

    private var window = BrowserPresentation()

    override func setUp() {
        _ = window.send(.moved(to: place(work)))
    }

    // MARK: - Spaces

    func testEachSpaceKeepsItsOwnChatAndItsPage() {
        _ = window.send(.goTo(.new, about: tab))
        _ = window.send(.started(threadID: chat))

        _ = window.send(.moved(to: place(home)))
        XCTAssertNil(window.threadID)
        XCTAssertNil(window.conversation?.pageTabID)

        _ = window.send(.moved(to: place(work)))
        XCTAssertEqual(window.threadID, chat)
        XCTAssertEqual(window.conversation?.begunID, chat)
        XCTAssertEqual(window.conversation?.pageTabID, tab, "The chat stays on the page it began on.")
        _ = window.send(.goTo(.new))
        XCTAssertNil(window.conversation?.begunID)
        XCTAssertNil(window.conversation?.pageTabID)
    }

    func testLockedSpaceShowsAndTakesNothingUntilItUnlocks() {
        _ = window.send(.goTo(.chat(chat)))
        _ = window.send(.search(address: "", inNewTab: false))
        _ = window.send(.moved(to: place(work, isLocked: true)))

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

        _ = window.send(.moved(to: place(work)))
        assertBrowsing(window)
        XCTAssertEqual(window.threadID, chat)
    }

    // MARK: - Words

    func testUnfinishedSearchComesBackOnlyWhereThereIsNoAddress() {
        _ = window.send(.search(address: "https://example.com", inNewTab: false))
        XCTAssertEqual(window.search?.selectsAddress, true)
        _ = window.send(.typedSearch("another"))
        _ = window.send(.close)
        _ = window.send(.search(address: "", inNewTab: false))
        XCTAssertEqual(window.search?.text, "")
        _ = window.send(.typedSearch("half a thou"))
        _ = window.send(.close)
        _ = window.send(.search(address: "", inNewTab: false))
        XCTAssertEqual(window.search?.text, "half a thou")

        XCTAssertEqual(window.send(.submit), [.open("half a thou", inNewTab: false)])
        _ = window.send(.opened)
        _ = window.send(.search(address: "", inNewTab: false))
        XCTAssertEqual(window.search?.text, "")
    }

    // MARK: - Sending

    func testOneTapSendsOnceToTheSpaceItWasWrittenIn() throws {
        XCTAssertEqual(window.send(.send(id: UUID(), text: "summarize", isReady: false, steers: false)), [])
        XCTAssertEqual(window.send(.send(id: UUID(), text: " ", isReady: true, steers: false)), [])

        let id = UUID()
        let effects = window.send(.send(id: id, text: "summarize ", isReady: true, steers: false))
        guard case .ask(let prompt) = try XCTUnwrap(effects.first)
        else { return XCTFail("Send hands over the prompt.") }
        XCTAssertEqual(prompt.text, "summarize")
        XCTAssertEqual(prompt.spaceID, work)
        XCTAssertEqual(window.send(.send(id: UUID(), text: "summarize", isReady: true, steers: false)), [])

        _ = window.send(.moved(to: place(home)))
        _ = window.send(.accepted(id, threadID: chat))
        XCTAssertNil(window.threadID, "The chat it began is the other Space's.")
        _ = window.send(.moved(to: place(work)))
        XCTAssertEqual(window.threadID, chat)
        XCTAssertFalse(window.send(.send(id: UUID(), text: "go on", isReady: true, steers: false)).isEmpty)
    }

    // MARK: - Sheets

    func testALateDismissalLeavesTheSheetThatReplacedItUp() {
        _ = window.send(.present(.downloads))
        _ = window.send(.present(.history))
        _ = window.send(.dismissed(.downloads))
        XCTAssertEqual(window.sheet, .history)
        _ = window.send(.dismissed(.history))
        assertBrowsing(window)
    }

    // MARK: - Actions - Fixtures

    private func place(_ space: UUID, isLocked: Bool = false) -> BrowserPresentation.Place {
        .init(spaceID: space, tabID: tab, isLocked: isLocked)
    }

    /// The page with nothing over it.
    private func assertBrowsing(_ window: BrowserPresentation, line: UInt = #line) {
        XCTAssertEqual(window.layer, .none, line: line)
        XCTAssertNil(window.modal, line: line)
    }
}
