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
        run(&window, .goTo(.chat(chat)))
        run(&window, .typedPrompt("follow up"))

        run(&window, .moved(to: place(home)))
        XCTAssertEqual(window.surface, .browsing(isCollapsed: false))
        XCTAssertNil(window.threadID)
        XCTAssertEqual(window.draft, "")

        run(&window, .moved(to: place(work)))
        XCTAssertEqual(window.threadID, chat)
        XCTAssertEqual(window.draft, "follow up")
        run(&window, .goTo(.new))
        XCTAssertEqual(window.draft, "budget")
    }

    func testLockedSpaceShowsAndTakesNothingUntilItUnlocks() {
        var window = asking(in: work, typing: "private words")
        run(&window, .moved(to: place(work, isLocked: true)))

        let events: [BrowserPresentation.Event] = [
            .ask(at: .new, about: tab, takesKeyboard: true), .search(address: "", inNewTab: false), .showOverview,
            .present(.history), .present(.downloads), .typedPrompt("replaced"), .goTo(.chat(chat)),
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

    func testWordsGoFromTheAddressFieldToAsk() {
        var window = browsing(in: work)
        run(&window, .search(address: "https://example.com", inNewTab: false))
        XCTAssertEqual(window.search?.selectsAddress, true)
        run(&window, .ask(at: .new, about: nil, takesKeyboard: true))
        XCTAssertEqual(window.surface, .browsing(isCollapsed: false))
        XCTAssertTrue(window.promptWantsFocus)
        XCTAssertEqual(window.draft, "", "An address nobody typed is not a prompt.")

        run(&window, .typedPrompt("why is it slow"))
        run(&window, .search(address: "", inNewTab: false))
        run(&window, .typedSearch("another"))
        run(&window, .ask(at: nil, about: nil, takesKeyboard: true))
        XCTAssertEqual(window.draft, "why is it slow\n\nanother")
        run(&window, .search(address: "", inNewTab: false))
        XCTAssertEqual(window.search?.text, "", "Words Ask took don't wait in the address field too.")
        run(&window, .typedSearch("half an address"))
        run(&window, .ask(at: .chat(chat), about: nil, takesKeyboard: false))
        XCTAssertEqual(window.draft, "", "A notification opening its chat takes no words along.")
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

    // MARK: - Places

    func testAChatStaysOnThePageItBeganOnAndTakesItsPageAlong() {
        var window = asking(in: work, typing: "summarize", about: tab)
        run(&window, .goTo(.list))
        run(&window, .goTo(.new))
        XCTAssertEqual(window.conversation?.pageTabID, tab, "Looking at the list leaves an unsent chat as it is.")

        run(&window, .started(threadID: chat))
        XCTAssertEqual(window.conversation?.place, .chat(chat))
        XCTAssertEqual(window.conversation?.begunID, chat)
        XCTAssertEqual(window.conversation?.pageTabID, tab)
        XCTAssertEqual(window.draft, "summarize")

        run(&window, .goTo(.new))
        XCTAssertNil(window.conversation?.begunID)
        XCTAssertNil(window.conversation?.pageTabID, "The next chat is about no page until it is asked about one.")
        run(&window, .goTo(.chat(chat)))
        XCTAssertEqual(window.draft, "summarize")
    }

    // MARK: - Sheets

    func testALateDismissalLeavesTheSheetThatReplacedItUp() {
        var window = asking(in: work, typing: "")
        run(&window, .present(.downloads))
        run(&window, .present(.history))
        run(&window, .dismissed(.downloads))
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
                XCTAssertTrue(!window.isFieldFocused || window.isComposing)
            }
        }
    }

    // MARK: - Actions - Fixtures

    private func randomEvent(
        sent: [BrowserPresentation.Prompt], using random: inout SeededGenerator
    ) -> BrowserPresentation.Event {
        let words = ["", " ", "one", "two words"].randomElement(using: &random)!
        let address = ["", "https://example.com"].randomElement(using: &random)!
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
            .ask(at: isOn ? .new : nil, about: isOn ? tab : nil, takesKeyboard: isOn), .typedPrompt(words),
            .send(id: UUID(fixed: 1000 + sent.count), isReady: isOn, steers: false),
            .send(id: UUID(fixed: 1000 + sent.count), isReady: true, steers: false),
            // A new chat is named by the store with an ID no Space has seen.
            .accepted(prompt, threadID: UUID(fixed: 12)), .refused(prompt), .started(threadID: UUID(fixed: 12)),
            .goTo(isOn ? .list : .new), .goTo(.chat(UUID(fixed: 10))), .chooseHost(.mac(UUID(fixed: 30))),
            .attachPage(isOn), .focusChanged(isOn), .promptWantsFocus(isOn), .findChanged(isPresented: isOn),
            .showOverview, .present(isOn ? .downloads : .history), .dismissed(isOn ? .downloads : .history), .close,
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

    private func asking(in space: UUID, typing words: String, about page: UUID? = nil) -> BrowserPresentation {
        var window = browsing(in: space)
        run(&window, .ask(at: .new, about: page, takesKeyboard: true))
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
