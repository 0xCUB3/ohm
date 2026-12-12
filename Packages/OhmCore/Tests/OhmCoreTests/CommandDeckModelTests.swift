import Foundation
import OhmCore
import Testing

@Suite("CommandDeckModel universal intent and rail rules")
struct CommandDeckModelTests {
    @Test("Prefilled current-page URL classifies as currentPage regardless of trailing slash or scheme")
    func currentPageClassification() {
        let intent = CommandDeckModel.classify(
            input: "https://news.ycombinator.com/",
            activeURL: "https://news.ycombinator.com",
            activeTitle: "Hacker News",
            isPrivate: false
        )
        #expect(intent == .currentPage(host: "news.ycombinator.com", title: "Hacker News"))
        #expect(intent.actionPillTitle == "Current Page")
        #expect(CommandDeckModel.matchesActivePage(input: "http://www.news.ycombinator.com/", activeURL: "https://news.ycombinator.com"))
    }

    @Test("Typing a new domain classifies as navigate, never search")
    func navigateClassification() {
        let intent = CommandDeckModel.classify(
            input: "swift.org/documentation",
            activeURL: "https://news.ycombinator.com",
            activeTitle: "Hacker News",
            isPrivate: false
        )
        #expect(intent == .navigate(host: "swift.org"))
        #expect(intent.actionPillTitle == "Go \u{21A9}\u{FE0E}")
        #expect(intent.leadingSymbolName == "globe")
    }

    @Test("Questions and /ask classify as ask in regular Spaces, and fall back to search in Private Spaces")
    func askVsPrivateClassification() {
        let regular = CommandDeckModel.classify(
            input: "summarize this article",
            activeURL: "https://webkit.org",
            activeTitle: "WebKit",
            isPrivate: false
        )
        #expect(regular == .ask(prompt: "summarize this article"))
        #expect(regular.actionPillTitle == "Ask \u{21A9}\u{FE0E}")
        #expect(regular.leadingSymbolName == OhmSymbol.ask)

        let priv = CommandDeckModel.classify(
            input: "summarize this article",
            activeURL: "https://webkit.org",
            activeTitle: "WebKit",
            isPrivate: true
        )
        #expect(priv == .search(query: "summarize this article"))
    }

    @Test("Scope prefixes parse cleanly and quick actions adapt to Private and platform split support")
    func scopeAndQuickActions() {
        let scoped = CommandDeckModel.classify(
            input: "@tabs webkit",
            activeURL: "https://news.ycombinator.com",
            activeTitle: "Hacker News",
            isPrivate: false
        )
        #expect(scoped == .scoped(.tabs, query: "webkit"))
        #expect(CommandDeckModel.activeScopeChip(for: scoped) == .tabs)

        let ipadActions = CommandDeckModel.quickActions(isPrivate: false, supportsSplit: true)
        #expect(ipadActions == [.askPage, .copyLink, .splitView, .findOnPage, .readerMode])

        let iphonePrivateActions = CommandDeckModel.quickActions(isPrivate: true, supportsSplit: false)
        #expect(iphonePrivateActions == [.copyLink, .findOnPage, .readerMode])

        #expect(CommandDeckModel.scopeChips(isPrivate: true).contains(.ask) == false)
    }
}
