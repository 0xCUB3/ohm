import Foundation
import Testing
@testable import OhmCore

@Suite("Effortless Chat Grounding & Intent Routing")
struct EffortlessChatTests {
    @Test("AutoContextGrounder matches referenced open tabs, split panes, and general queries while blocking Private Spaces")
    func autoGrounderMatchesNaturally() {
        let profileID = UUID()
        let work = BrowserSpace(profileID: profileID, name: "Work", kind: .everyday)
        let activeTab = BrowserTab(spaceID: work.id, title: "Hacker News", urlString: "https://news.ycombinator.com")
        let stripeTab = BrowserTab(spaceID: work.id, title: "Stripe Webhooks", urlString: "https://stripe.com/docs/webhooks", whyOpened: "webhook retries")
        let prTab = BrowserTab(spaceID: work.id, title: "PR #42 Checkout", urlString: "https://github.com/acme/ohm/pull/42")

        // Mentioning "stripe" automatically attaches the Stripe tab with zero manual @ syntax.
        let stripeGround = AutoContextGrounder.ground(
            prompt: "Compare this with my stripe tab",
            activeTab: activeTab,
            activeSpaceIsPrivate: false,
            companionSplitTab: nil,
            openNonPrivateTabs: [activeTab, stripeTab, prTab],
            explicitAttachedTabIDs: []
        )
        #expect(stripeGround.includeActivePage == true)
        #expect(stripeGround.autoAttachedTabIDs == [stripeTab.id])

        // Mentioning "both panes" attaches the companion split tab automatically.
        let splitGround = AutoContextGrounder.ground(
            prompt: "Compare both panes and highlight conflicts",
            activeTab: activeTab,
            activeSpaceIsPrivate: false,
            companionSplitTab: prTab,
            openNonPrivateTabs: [activeTab, stripeTab, prTab],
            explicitAttachedTabIDs: []
        )
        #expect(splitGround.autoAttachedTabIDs == [prTab.id])

        // Pure general coding question doesn't drag in unrelated Hacker News DOM noise.
        let generalGround = AutoContextGrounder.ground(
            prompt: "Write a Swift actor for token bucket rate limiting",
            activeTab: activeTab,
            activeSpaceIsPrivate: false,
            companionSplitTab: nil,
            openNonPrivateTabs: [activeTab, stripeTab],
            explicitAttachedTabIDs: []
        )
        #expect(generalGround.includeActivePage == false)
        #expect(generalGround.autoAttachedTabIDs.isEmpty)

        // Private Space is structurally blocked.
        let privateGround = AutoContextGrounder.ground(
            prompt: "Summarize all my open tabs",
            activeTab: activeTab,
            activeSpaceIsPrivate: true,
            companionSplitTab: prTab,
            openNonPrivateTabs: [activeTab, stripeTab, prTab],
            explicitAttachedTabIDs: []
        )
        #expect(privateGround.includeActivePage == false)
        #expect(privateGround.autoAttachedTabIDs.isEmpty)
    }

    @Test("BrowserChatActionRouter catches direct browser actions and leaves compound multi-step prompts to the agent")
    func chatActionRouter() {
        #expect(BrowserChatActionRouter.match("Switch to reader mode") == .toggleReader(enable: true))
        #expect(BrowserChatActionRouter.match("Clean up old tabs") == .archiveStaleTabs)
        #expect(BrowserChatActionRouter.match("Undo that") == .undoLastAgentAction)
        #expect(BrowserChatActionRouter.match("Send this tab to Mac Studio", linkedDeviceNames: ["Mac Studio"]) == .sendActiveTabToDevice(deviceQuery: "mac studio"))
        #expect(BrowserChatActionRouter.match("Switch to Work space", spaceNames: ["Work"]) == .switchSpace(nameQuery: "work"))

        // Routine prompt routes cleanly.
        if case .createRoutine(let draft) = BrowserChatActionRouter.match("Every morning at 8am summarize HN") {
            #expect(draft.schedule == .daily(hour: 8, minute: 0))
        } else {
            Issue.record("Expected createRoutine intent")
        }

        // Compound multi-step prompt must NOT be hijacked — let the full agent orchestrate it!
        #expect(BrowserChatActionRouter.match("Open reader mode and then summarize the key arguments") == nil)
        #expect(BrowserChatActionRouter.match("Switch to Private space", spaceNames: ["Private"]) == nil)
    }

    @Test("Command Bar surfaces Ask Ohm for natural-language questions outside Private Spaces")
    @MainActor
    func commandBarOffersAskOhm() {
        let store = BrowserStore.sample()
        let results = store.rankCommandBar(query: "Compare SQLite WAL vs Postgres?")
        #expect(results.contains(where: { $0.id == "ask-ohm-query" }))
        #expect(results.last?.id.hasPrefix("search-") == true)

        // Plain domain still navigates instead of asking.
        let urlResults = store.rankCommandBar(query: "stripe.com")
        #expect(!urlResults.contains(where: { $0.id == "ask-ohm-query" }))

        // Private Space never offers Ask Ohm in Command Bar.
        let priv = store.ensurePrivateSpace()
        store.selectSpace(priv.id)
        let privResults = store.rankCommandBar(query: "Compare SQLite WAL vs Postgres?")
        #expect(!privResults.contains(where: { $0.id == "ask-ohm-query" }))
    }
}
