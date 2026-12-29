import OhmCore
import OhmDeviceLink
import SwiftUI
import WebKit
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

    func testRunningChatEndStaysReachableAboveComposer() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let tab = TabState.Seed(id: UUID(), title: "New Tab", url: nil, placement: .current)
        let space = SpaceState.Seed(
            id: UUID(), profileID: UUID(), name: "Work", symbol: "square", accent: .indigo, folders: [], tabs: [tab])
        let browser = BrowserStore.hostingPages(
            SessionState.Seed(spaces: [space]), showing: space.id, tabs: [space.id: tab.id],
            workspaceKind: .persistent, core: .hostingPages(contentRuleLists: EmptyAskLayoutRuleLists()))
        let pages = MobileBrowserPageStore(
            browser: browser, workspaceKind: .persistent, usesEphemeralWebsiteDataStores: true)
        let spaceAccess = BrowserSpaceAccessController(
            core: browser.core, authenticator: AllowAskLayoutAuthenticator())
        let model = MobileBrowserRootModel(
            browser: browser, pages: pages, spaceAccess: spaceAccess, windowState: nil, startupBehavior: .lastActiveTab)
        let intelligenceHost = OhmIntelligenceHost {
            OhmIntelligence(
                local: { _, _ in CapturingAskBackend(holdsOpen: true) },
                hosting: { _, _ in nil })
        }
        let intelligence = intelligenceHost.activate()
        let ask = intelligence.ask
        ask.isSpaceLocked = { _ in false }
        model.ohm = intelligenceHost
        model.prepareBrowser()
        model.sceneDidChange(to: .active)
        let steps = (1...8).map { index in
            BrowserAskStep(
                id: "step-\(index)", toolName: "bash", detail: "Ran check \(index)",
                kind: .command, isFinished: true, startedAt: .now, finishedAt: .now)
        }
        var runningTurn = BrowserAskTurn(
            id: UUID(), prompt: "Audit the layout across phones and tablets",
            reply: "Checking the current screens now.\n\nEnd marker FINAL_STEP_TEXT.",
            state: .running, startedAt: .now, finishedAt: nil)
        runningTurn.steps = steps
        let chat = BrowserAskThread(
            id: UUID(), title: "Running Mac Chat", turns: [runningTurn], spaceID: space.id)
        ask.threads = [chat]
        model.showAsk(.chat(chat.id))
        XCTAssertTrue(model.canChat)
        XCTAssertEqual(model.presentation.conversation?.place, .chat(chat.id))

        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 393, height: 852)
        window.rootViewController = UIHostingController(
            rootView: OrbitMobileAskView(model: model, bottomOverlayInset: 100)
                .environment(intelligenceHost))
        window.makeKeyAndVisible()
        defer { window.isHidden = true }

        var scroll: UIScrollView?
        for _ in 0..<80 where scroll == nil {
            try await Task.sleep(for: .milliseconds(25))
            scroll = transcriptScrollView(in: window)
        }
        let transcript = try XCTUnwrap(scroll)
        var grown = runningTurn
        grown.steps.append(
            contentsOf: (9...14).map {
                BrowserAskStep(
                    id: "step-\($0)", toolName: "bash", detail: "Extra step \($0)",
                    kind: .command, isFinished: true, startedAt: .now, finishedAt: .now)
            })
        let rows = (1...24).map {
            "| Row \($0) | Long detail description for row \($0) to ensure scrolling | $\($0).99 |"
        }
        .joined(separator: "\n")
        grown.reply += "\n\n| Item | Detail | Price |\n| --- | --- | --- |\n\(rows)\n\nBottom sentinel FINAL_STEP_TEXT."
        var updated = chat
        updated.turns = [grown]
        ask.threads = [updated]
        try await Task.sleep(for: .milliseconds(500))

        let insets = transcript.adjustedContentInset
        let maxY = max(-insets.top, transcript.contentSize.height - (transcript.bounds.height - insets.bottom))
        transcript.setContentOffset(CGPoint(x: 0, y: maxY), animated: false)
        try await Task.sleep(for: .milliseconds(250))

        XCTAssertGreaterThan(
            insets.bottom, 100,
            "Transcript bottom inset (\(insets.bottom)) must reserve room for the bottom bar and composer")
        let endFrame = frame(ofTextWith: "FINAL_STEP_TEXT", in: transcript)
        XCTAssertFalse(endFrame.isEmpty)
        let visibleBottom = transcript.convert(transcript.bounds, to: nil).maxY - insets.bottom
        XCTAssertLessThanOrEqual(
            endFrame.maxY, visibleBottom + 1,
            "End of running chat (\(endFrame.maxY)) must scroll above composer inset (\(visibleBottom))")

        // Also capture screenshot on disk for visual check.
        // Rotate / resize to regular iPad width too.
        window.frame = CGRect(x: 0, y: 0, width: 1024, height: 768)
        try await Task.sleep(for: .milliseconds(350))
        if let padScroll = transcriptScrollView(in: window) {
            let padInsets = padScroll.adjustedContentInset
            let padMaxY = max(
                -padInsets.top, padScroll.contentSize.height - (padScroll.bounds.height - padInsets.bottom))
            padScroll.setContentOffset(CGPoint(x: 0, y: padMaxY), animated: false)
            try await Task.sleep(for: .milliseconds(250))
            let padEnd = frame(ofTextWith: "FINAL_STEP_TEXT", in: padScroll)
            XCTAssertFalse(padEnd.isEmpty)
            let padVisibleBottom = padScroll.convert(padScroll.bounds, to: nil).maxY - padInsets.bottom
            XCTAssertLessThanOrEqual(
                padEnd.maxY, padVisibleBottom + 1,
                "End of running chat on iPad (\(padEnd.maxY)) must scroll above composer (\(padVisibleBottom))")
        }
    }

    private func transcriptScrollView(in view: UIView) -> UIScrollView? {
        if let scroll = view as? UIScrollView, !(scroll is OrbitAskTextScroller), !(scroll is UITextView),
            scroll.bounds.height > 200, scroll.bounds.width > 250
        {
            return scroll
        }
        for sub in view.subviews {
            if let found = transcriptScrollView(in: sub) { return found }
        }
        return nil
    }

    private func frame(ofTextWith words: String, in view: UIView) -> CGRect {
        if let text = view as? UITextView {
            return text.text.contains(words) ? text.convert(text.bounds, to: nil) : .zero
        }
        return view.subviews.lazy.map { self.frame(ofTextWith: words, in: $0) }.first { !$0.isEmpty } ?? .zero
    }
}

@MainActor
private final class EmptyAskLayoutRuleLists: BrowserContentRuleListProviding {
    func balancedRuleLists() async throws -> [WKContentRuleList] { [] }
}

@MainActor
private final class AllowAskLayoutAuthenticator: BrowserDeviceAuthenticating {
    func authenticate(reason: String) async throws -> Bool { true }
}
