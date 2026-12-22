import XCTest

@testable import OhmMobile

/// The transitions of `BrowserPresentation` that would break without anyone
/// noticing: whose words show where, what a lock leaves readable, and how
/// often a tap sends.
final class BrowserPresentationTests: XCTestCase {
    private let work = UUID(fixed: 1)
    private let home = UUID(fixed: 2)
    private let tab = UUID(fixed: 3)
    private let chat = UUID(fixed: 4)

    // MARK: - Spaces

    func testEachSpaceKeepsItsOwnDraftAndChat() {
        var window = asking(in: work, typing: "budget")
        run(&window, .openThread(.init(id: chat, spaceIDs: [work])))
        run(&window, .typedPrompt("follow up"))

        run(&window, .moved(to: place(home)))
        XCTAssertEqual(window.surface, .browsing(isCollapsed: false))
        XCTAssertNil(window.threadID)
        XCTAssertEqual(window.draft, "")

        run(&window, .openThread(.init(id: chat, spaceIDs: [work])))
        run(&window, .openThread(.init(id: chat, spaceIDs: [work, home])))
        XCTAssertNil(window.threadID, "Another Space's chat must never open here.")

        run(&window, .moved(to: place(work)))
        XCTAssertEqual(window.threadID, chat)
        XCTAssertEqual(window.draft, "follow up")
        run(&window, .newThread)
        XCTAssertEqual(window.draft, "budget")
    }

    func testLockedSpaceShowsAndTakesNothingUntilItUnlocks() {
        var window = asking(in: work, typing: "private words")
        run(&window, .moved(to: place(work, isLocked: true)))

        let events: [BrowserPresentation.Event] = [
            .ask(attachingPage: true), .search(address: "", inNewTab: false), .showOverview, .present(.history),
            .present(.threads), .typedPrompt("replaced"), .openThread(.init(id: chat, spaceIDs: [work])),
            .send(id: UUID(), isReady: true, steers: false), .findChanged(isPresented: true), .close,
        ]
        for event in events {
            XCTAssertEqual(window.apply(event), [], "\(event)")
            XCTAssertEqual(window.surface, .locked, "\(event)")
            XCTAssertNil(window.conversation, "\(event)")
            XCTAssertEqual(window.draft, "", "\(event)")
        }

        run(&window, .moved(to: place(work)))
        XCTAssertEqual(window.surface, .browsing(isCollapsed: false))
        XCTAssertEqual(window.draft, "private words")
    }

    // MARK: - Words

    func testWordsMoveBetweenSearchAndAsk() {
        var window = browsing(in: work)
        run(&window, .search(address: "https://example.com", inNewTab: false))
        XCTAssertEqual(window.search?.selectsAddress, true)
        run(&window, .ask(attachingPage: nil))
        XCTAssertEqual(window.draft, "", "An address nobody typed is not a prompt.")

        run(&window, .typedPrompt("why is it slow"))
        run(&window, .switchToSearch(address: "https://example.com", inNewTab: false))
        XCTAssertEqual(window.search?.text, "why is it slow")
        run(&window, .typedSearch("why is it slow today"))
        run(&window, .close)
        XCTAssertEqual(window.draft, "why is it slow today", "Words that came from Ask go back to it.")

        run(&window, .search(address: "https://example.com", inNewTab: false))
        XCTAssertEqual(window.search?.text, "https://example.com")
        run(&window, .typedSearch("another"))
        run(&window, .ask(attachingPage: nil))
        XCTAssertEqual(window.draft, "why is it slow today\n\nanother")
    }

    func testUnfinishedSearchComesBackOnlyWhereThereIsNoAddress() {
        var window = browsing(in: work)
        run(&window, .search(address: "", inNewTab: false))
        run(&window, .typedSearch("half a thou"))
        run(&window, .close)
        run(&window, .search(address: "", inNewTab: false))
        XCTAssertEqual(window.search?.text, "half a thou")

        XCTAssertEqual(window.apply(.submit), [.open("half a thou", inNewTab: false)])
        run(&window, .opened)
        run(&window, .search(address: "", inNewTab: false))
        XCTAssertEqual(window.search?.text, "")
    }

    // MARK: - Sending

    func testOneTapSendsOnceAndARefusedPromptComesBack() throws {
        var window = asking(in: work, typing: "summarize")
        XCTAssertEqual(window.apply(.send(id: UUID(), isReady: false, steers: false)), [])
        XCTAssertEqual(window.draft, "summarize", "A Mac out of reach leaves the prompt alone.")

        let id = UUID()
        guard case .ask(let prompt) = try XCTUnwrap(window.apply(.send(id: id, isReady: true, steers: false)).first)
        else { return XCTFail("Send hands over the prompt.") }
        XCTAssertEqual(prompt.text, "summarize")
        XCTAssertEqual(prompt.spaceID, work)
        run(&window, .typedPrompt("and then"))
        XCTAssertEqual(window.apply(.send(id: UUID(), isReady: true, steers: false)), [])

        run(&window, .moved(to: place(home)))
        run(&window, .refused(id))
        XCTAssertEqual(window.draft, "")
        run(&window, .moved(to: place(work)))
        XCTAssertEqual(window.draft, "summarize\n\nand then")
    }

    func testAFinishedReplyChangesNothingOnScreen() {
        var window = asking(in: work, typing: "next")
        run(&window, .openThread(.init(id: chat, spaceIDs: [])))
        run(&window, .search(address: "https://example.com", inNewTab: false))
        run(&window, .typedSearch("news"))
        let before = window
        run(&window, .turnEnded(threadID: chat, returning: "queued"))
        XCTAssertEqual(window.surface, before.surface)
        XCTAssertEqual(window.threadID, before.threadID)
        XCTAssertEqual(window.draft, "queued")
    }

    // MARK: - Sheets

    func testALateDismissalLeavesTheSheetThatReplacedItUp() {
        var window = asking(in: work, typing: "")
        run(&window, .present(.threads))
        run(&window, .present(.history))
        run(&window, .dismissed(.threads))
        XCTAssertEqual(window.sheet, .history)
        run(&window, .dismissed(.history))
        XCTAssertEqual(window.surface, .browsing(isCollapsed: false))
    }

    // MARK: - Laws

    /// Runs the laws the design was proven against over the shipping type:
    /// long random runs, the same ones every time.
    func testRandomRunsKeepTheLaws() {
        var random = SeededGenerator(state: 0x0A5C)
        for _ in 0..<200 {
            var window = BrowserPresentation()
            var taps = 0
            var sent: [BrowserPresentation.Prompt] = []
            for _ in 0..<60 {
                let before = window
                let event = randomEvent(sent: sent, using: &random)
                let effects = window.apply(event)
                let prompts = effects.compactMap { effect -> BrowserPresentation.Prompt? in
                    if case .ask(let prompt) = effect { return prompt }
                    return nil
                }
                if case .send = event { taps += 1 }
                sent += prompts

                XCTAssertLessThanOrEqual(sent.count, taps)
                XCTAssertTrue(prompts.allSatisfy { $0.spaceID == window.place.spaceID })
                XCTAssertEqual(window.surface == .locked, window.place.isLocked)
                XCTAssertTrue(!window.place.isLocked || window.draft.isEmpty && window.threadID == nil)
                XCTAssertTrue(
                    window.threadID.map { owner(of: $0) == nil || owner(of: $0) == window.place.spaceID } ?? true)
                XCTAssertTrue(!window.isFieldFocused || window.isComposing)
                if case .turnEnded = event {
                    XCTAssertEqual(window.surface, before.surface)
                    XCTAssertEqual(window.threadID, before.threadID)
                    XCTAssertTrue(
                        before.draft.allSatisfy(\.isWhitespace) || window.draft.hasSuffix(before.draft))
                }
            }
        }
    }

    // MARK: - Actions - Fixtures

    /// Chats 10 and 11 belong to one Space each, and 12 to none.
    private func owner(of thread: UUID) -> UUID? {
        [UUID(fixed: 10): work, UUID(fixed: 11): home][thread]
    }

    private func randomEvent(
        sent: [BrowserPresentation.Prompt], using random: inout SeededGenerator
    ) -> BrowserPresentation.Event {
        let words = ["", " ", "one", "two words"].randomElement(using: &random)!
        let address = ["", "https://example.com"].randomElement(using: &random)!
        let thread = [10, 11, 12].randomElement(using: &random).map { UUID(fixed: $0) }!
        let isOn = Bool.random(using: &random)
        let place = BrowserPresentation.Place(
            spaceID: [work, home].randomElement(using: &random)!,
            tabID: UUID(fixed: 20 + .random(in: 0..<3, using: &random)),
            isLocked: Int.random(in: 0..<4, using: &random) == 0,
            canAsk: Int.random(in: 0..<8, using: &random) != 0)
        let prompt = sent.randomElement(using: &random)?.id ?? UUID(fixed: 99)
        let events: [BrowserPresentation.Event] = [
            .moved(to: place), .moved(to: place), .scrolled(isCollapsed: isOn), .keyboardChanged(isShown: isOn),
            .sceneChanged, .search(address: address, inNewTab: isOn), .typedSearch(words), .submit, .opened,
            .ask(attachingPage: isOn), .switchToSearch(address: address, inNewTab: isOn), .typedPrompt(words),
            .send(id: UUID(fixed: 1000 + sent.count), isReady: isOn, steers: false),
            .send(id: UUID(fixed: 1000 + sent.count), isReady: true, steers: false),
            // A new chat is named by the store with an ID no Space has seen.
            .accepted(prompt, threadID: UUID(fixed: 12)), .refused(prompt), .started(threadID: UUID(fixed: 12)),
            .turnEnded(threadID: thread, returning: words),
            .openThread(.init(id: thread, spaceIDs: owner(of: thread).map { [$0] } ?? [])), .newThread,
            .chooseMac(UUID(fixed: 30)), .attachPage(isOn), .focusChanged(isOn), .findChanged(isPresented: isOn),
            .showOverview, .present(isOn ? .threads : .history), .dismissed(isOn ? .threads : .history), .close,
        ]
        return events.randomElement(using: &random)!
    }

    private func place(_ space: UUID, isLocked: Bool = false) -> BrowserPresentation.Place {
        .init(spaceID: space, tabID: tab, isLocked: isLocked)
    }

    private func browsing(in space: UUID) -> BrowserPresentation {
        var window = BrowserPresentation()
        run(&window, .moved(to: place(space)))
        return window
    }

    private func asking(in space: UUID, typing words: String) -> BrowserPresentation {
        var window = browsing(in: space)
        run(&window, .ask(attachingPage: false))
        run(&window, .typedPrompt(words))
        return window
    }

    private func run(_ window: inout BrowserPresentation, _ event: BrowserPresentation.Event) {
        _ = window.apply(event)
    }
}

/// SplitMix64, so every run of the suite walks the same paths.
private struct SeededGenerator: RandomNumberGenerator {
    var state: UInt64

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var value = state
        value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
        return value ^ (value >> 31)
    }
}
