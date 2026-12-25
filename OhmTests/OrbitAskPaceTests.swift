import XCTest

@testable import Ohm

/// Words of a reply show late enough to come evenly, and never so late that the person waits for them.
@MainActor
final class OrbitAskPaceTests: XCTestCase {
    func testEveryWordShowsWholeAndInTimeHoweverUnevenlyItCame() {
        let text = String(repeating: "Pinned tabs stay where they are, and 引っ越し never moves them. ", count: 40)
        var pacer = OrbitAskPacer()
        var arrivals: [(count: Int, time: Double)] = []
        var (count, now) = (0, 0.0)
        while pacer.shown < text.utf8.count {
            // Bursts with pauses between.
            if count < text.count, Int(now * 30) % 9 == 0 {
                count = min(text.count, count + 70)
                arrivals.append((text.prefix(count).utf8.count, now))
            }
            let came = String(text.prefix(count))
            pacer.advance(in: came.utf8, by: 1.0 / 30)
            now += 1.0 / 30
            let shown = String(decoding: came.utf8.prefix(pacer.shown), as: UTF8.self)
            XCTAssertTrue(came.hasPrefix(shown), "No character is cut in two.")
            // The last word waits for its end, which a later part may bring.
            let late = arrivals.dropLast().first { $0.count > pacer.shown + 20 }
            XCTAssertLessThan(now - (late?.time ?? now), 0.20)
            guard now < 60 else { return XCTFail("Never all shown") }
        }
    }

    func testNothingShowsAsMarkdownFirst() {
        func shown(_ text: String) -> String { OrbitAskPace.closing(text[...]) }
        XCTAssertEqual(shown("It is **very"), "It is **very**")
        XCTAssertEqual(shown("Run `git"), "Run `git`")
        XCTAssertEqual(shown("See [the docs](https://exa"), "See")
        XCTAssertEqual(shown("Take $x +"), "Take")
        XCTAssertEqual(shown("It costs $5 a"), "It costs $5 a")
        XCTAssertEqual(shown("Here:\n\n| A | B |\n|---|"), "Here:\n\n")
        XCTAssertEqual(shown("| A | B |\n|---|---|\n| 1 | 2 |\n| 3"), "| A | B |\n|---|---|\n| 1 | 2 |\n")
        XCTAssertEqual(shown("```swift\nlet a = \"**\""), "```swift\nlet a = \"**\"")
    }

    func testDeltaBatcherFlushesFirstTextImmediatelyAndClampsTextInterval() async {
        var flushed: [(String, String)] = []
        let batcher = AskDeltaBatcher(interval: .milliseconds(500)) { text, reasoning, _ in
            flushed.append((text, reasoning))
        }
        batcher.appendReasoning("think")
        XCTAssertEqual(flushed.count, 1)
        XCTAssertEqual(flushed.last?.1, "think")

        // First text delta flushes immediately even right after reasoning.
        batcher.appendText("Hi")
        XCTAssertEqual(flushed.count, 2)
        XCTAssertEqual(flushed.last?.0, "Hi")

        // Subsequent text deltas coalesce and flush under the 16 ms clamp, not 500 ms.
        batcher.appendText(" there")
        XCTAssertEqual(flushed.count, 2)
        let deadline = ContinuousClock.now + .milliseconds(150)
        while flushed.count < 3, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertEqual(flushed.count, 3)
        XCTAssertEqual(flushed.last?.0, " there")
        batcher.cancel()
    }
}
