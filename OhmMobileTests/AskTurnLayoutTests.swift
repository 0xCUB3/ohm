import OhmDeviceLink
import SwiftUI
import XCTest

@testable import OhmMobile

@MainActor
final class AskTurnLayoutTests: XCTestCase {
    private struct Chat: View {
        let ask: AskSessionStore
        let chat: BrowserAskThread
        @State private var places = OrbitAskTurnPlaces()

        var body: some View {
            ScrollView {
                OrbitAskTurns(turns: chat.turns, places: places, spacing: 20) { _, turn in
                    OrbitAskTurnView(latest: turn, thread: chat, ask: ask, isCompact: true, onEditAndResend: { _ in })
                } footer: {
                }
            }
        }
    }

    func testAMessageAfterAReplyWithTablesLiesBelowIt() async throws {
        // One column with far more words than the others makes the table's height depend on what it is offered.
        let rows = [80, 42, 30, 34, 40, 26, 42].enumerated().map { index, words in
            "| Provider \(index) | \(Array(repeating: "words", count: words).joined(separator: " ")) | $\(index).99 flat |"
        }
        let reply = """
            **Prices**

            | Provider | What it is like | Price |
            | --- | --- | --- |
            \(rows.joined(separator: "\n"))

            The end of the reply, which nothing may cover.
            """
        let turns = [("First question", reply), ("Second question", "Short.")].map { prompt, reply in
            BrowserAskTurn(id: UUID(), prompt: prompt, reply: reply, state: .done, startedAt: .now, finishedAt: .now)
        }
        let ask = AskSessionStore(
            local: nil, remote: CapturingAskBackend(),
            deviceLink: DeviceLinkSessionStore(bridge: OhmDeviceLinkBridge(), hosting: nil),
            archive: OhmLocalArchive(url: FileManager.default.temporaryDirectory.appending(path: "\(UUID()).json")))
        let chat = BrowserAskThread(id: UUID(), title: "Chat", turns: turns, spaceID: UUID())
        ask.threads = [chat]
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: Chat(ask: ask, chat: chat))
        window.makeKeyAndVisible()
        defer { window.isHidden = true }

        var (end, next): (CGRect, CGRect) = (.zero, .zero)
        for _ in 0..<100 where end.isEmpty || next.isEmpty {
            try await Task.sleep(for: .milliseconds(20))
            end = frame(ofTextWith: "nothing may cover", in: window)
            next = frame(ofTextWith: "Second question", in: window)
        }
        try await Task.sleep(for: .milliseconds(300))
        end = frame(ofTextWith: "nothing may cover", in: window)
        next = frame(ofTextWith: "Second question", in: window)
        XCTAssertFalse(end.isEmpty || next.isEmpty)
        XCTAssertGreaterThanOrEqual(next.minY, end.maxY)
    }

    private func frame(ofTextWith words: String, in view: UIView) -> CGRect {
        if let text = view as? UITextView {
            return text.text.contains(words) ? text.convert(text.bounds, to: nil) : .zero
        }
        return view.subviews.lazy.map { self.frame(ofTextWith: words, in: $0) }.first { !$0.isEmpty } ?? .zero
    }
}
