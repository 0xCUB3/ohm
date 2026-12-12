import Foundation
import OhmCore
import Testing

@Suite("Browser Intuition Primitives & Opus Red-Team Regressions")
struct BrowserIntuitionTests {
    // MARK: - Since You Left (PageVisitMemoryStore)

    @Test("Since You Left detects new blocks, scrubs volatile noise, preserves max scroll, scopes by profile, strips secret queries, and preserves SPA hash routes")
    func sinceYouLeftDiffNoisePrivacyAndProfiles() throws {
        var memory = PageVisitMemoryStore()
        let url = "https://github.com/acme/repo/pull/42"
        let profileA = UUID()
        let profileB = UUID()
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        let t1 = t0.addingTimeInterval(7200)

        // URL normalization regressions:
        // 1. Secret query parameters are stripped; www. is stripped.
        #expect(
            PageVisitMemoryStore.normalizeURL("https://www.example.com/reset?token=abc123&utm_source=x")
                == "https://example.com/reset"
        )
        // 2. SPA hash routes (Gmail #inbox/FMfcg vs #sent) stay distinct!
        let gmailThread = PageVisitMemoryStore.normalizeURL("https://mail.google.com/mail/u/0/#inbox/FMfcg123")
        let gmailSent = PageVisitMemoryStore.normalizeURL("https://mail.google.com/mail/u/0/#sent")
        #expect(gmailThread != nil && gmailSent != nil && gmailThread != gmailSent)
        // 3. Plain anchor jumps are still dropped.
        #expect(
            PageVisitMemoryStore.normalizeURL("https://docs.example.com/api#section-2")
                == "https://docs.example.com/api"
        )

        let baseline: [(text: String, selectorHint: String)] = [
            ("Initial PR description detailing retry backoff logic for webhook delivery.", ""),
            ("Reviewer A commented 2 minutes ago (142 points): please add jitter to the backoff.", ""),
            ("Reviewer B commented an hour ago · 12K views: looks good once tests pass.", ""),
            ("CI status check updated 2 weeks ago: passed for unit tests and integration suite.", ""),
        ]

        // Private Space visits must never be recorded or diffed.
        memory.recordVisit(urlString: url, scrollY: 4200, viewportHeight: 800, blocks: baseline, isPrivate: true, profileID: profileA, visitedAt: t0)
        #expect(memory.snapshotsByURL.isEmpty)

        // Record normal visit in Profile A with deep scroll 4200.
        memory.recordVisit(urlString: url, scrollY: 4200, viewportHeight: 800, blocks: baseline, isPrivate: false, profileID: profileA, visitedAt: t0)
        #expect(memory.snapshotsByURL.count == 1)

        // Verify persisted JSON contains ZERO raw page text PII!
        let encoded = String(data: try JSONEncoder().encode(memory), encoding: .utf8) ?? ""
        #expect(!encoded.contains("retry backoff"))
        #expect(!encoded.contains("Reviewer A"))

        // Profile B must NOT diff against Profile A's visit at the same URL!
        #expect(memory.diffAgainstPrevious(urlString: url, currentBlocks: baseline, isPrivate: false, profileID: profileB, now: t1) == nil)

        // Volatile-time & counter churn ("3h", "2 weeks ago", "18K views", "189 points") triggers ZERO false-positive diffs.
        let noisyOnly: [(text: String, selectorHint: String)] = [
            ("Initial PR description detailing retry backoff logic for webhook delivery.", ""),
            ("Reviewer A commented 3h (189 points): please add jitter to the backoff.", ""),
            ("Reviewer B commented yesterday · 18K views: looks good once tests pass.", ""),
            ("CI status check updated 3 weeks ago: passed for unit tests and integration suite.", ""),
        ]
        let noDiff = memory.diffAgainstPrevious(urlString: url, currentBlocks: noisyOnly, isPrivate: false, profileID: profileA, now: t1)
        #expect(noDiff != nil)
        #expect(noDiff?.addedOrChangedBlocks.isEmpty == true)
        #expect(noDiff?.previousScrollY == 4200)

        // Immediate reload (< 45s) produces nil instead of "Last read just now".
        #expect(memory.diffAgainstPrevious(urlString: url, currentBlocks: noisyOnly, isPrivate: false, profileID: profileA, now: t0.addingTimeInterval(10)) == nil)

        // New comment added -> exactly 1 changed block.
        var withNewComment = noisyOnly
        withNewComment.append(("Maintainer approved and requested squash merge after final check.", ""))
        let diff = memory.diffAgainstPrevious(urlString: url, currentBlocks: withNewComment, isPrivate: false, profileID: profileA, now: t1)
        #expect(diff?.addedOrChangedBlocks.count == 1)
        #expect(diff?.relativeAgeLabel(now: t1) == "2h ago")

        // preserveMaxScroll: a shallow top-of-page record (scrollY = 0) must NOT wipe scrollY 4200!
        memory.recordVisit(urlString: url, scrollY: 0, viewportHeight: 800, blocks: baseline, isPrivate: false, profileID: profileA, preserveMaxScroll: true, visitedAt: t1)
        let afterReload = memory.diffAgainstPrevious(urlString: url, currentBlocks: baseline, isPrivate: false, profileID: profileA, now: t1.addingTimeInterval(300))
        #expect(afterReload?.previousScrollY == 4200)

        // >75% churn suppresses change washes completely.
        let fullChurn: [(text: String, selectorHint: String)] = [
            ("Completely unrelated story one about rockets launching tomorrow.", ""),
            ("Completely unrelated story two about compiler optimization passes.", ""),
            ("Completely unrelated story three about database MVCC snapshots.", ""),
            ("Completely unrelated story four about distributed consensus.", ""),
        ]
        let churnDiff = memory.diffAgainstPrevious(urlString: url, currentBlocks: fullChurn, isPrivate: false, profileID: profileA, now: t1.addingTimeInterval(300))
        #expect(churnDiff?.addedOrChangedBlocks.isEmpty == true)
    }

    // MARK: - Live Watch Delta Formatting, Conditions & Polarity

    @Test("WatchDeltaFormatter handles currency-anchored prices, inclusive bounds, negation guards, natural phrasing, and polarity")
    func watchDeltaAndConditionsRegressions() {
        #expect(WatchDeltaFormatter.format(previous: "$450", current: "$412") == "$412 ↓38")
        #expect(WatchDeltaFormatter.format(previous: "$400", current: "$425") == "$425 ↑25")
        #expect(WatchDeltaFormatter.format(previous: "failing", current: "passing") == "failing → passing")
        #expect(WatchDeltaFormatter.format(previous: nil, current: "In Stock") == "In Stock")

        // Opus harness regressions:
        #expect(WatchDeltaFormatter.matchesCondition("under $50", value: "-20% $79.99 List Price: $99.99") == false)
        #expect(WatchDeltaFormatter.matchesCondition("under $50", value: "Only 3 left in stock - $79.00") == false)
        #expect(WatchDeltaFormatter.matchesCondition("under $50", value: "-20% $42.50 List Price: $55.00") == true)
        #expect(WatchDeltaFormatter.matchesCondition("<= 400", value: "$400") == true)
        #expect(WatchDeltaFormatter.matchesCondition(">= 90%", value: "90%") == true)
        #expect(WatchDeltaFormatter.matchesCondition("in stock", value: "Not in stock") == false)
        #expect(WatchDeltaFormatter.matchesCondition("in stock", value: "In Stock — ships tomorrow") == true)
        #expect(WatchDeltaFormatter.matchesCondition("drops below 400", value: "$350") == true)
        #expect(WatchDeltaFormatter.matchesCondition("not sold out", value: "Sold Out") == false)

        // Polarity prevents painting bad changes emerald green.
        #expect(WatchDeltaFormatter.polarity(condition: nil, previous: "$400", current: "$438") == .unfavorable)
        #expect(WatchDeltaFormatter.polarity(condition: nil, previous: "$450", current: "$412") == .favorable)
        #expect(WatchDeltaFormatter.polarity(condition: nil, previous: "passing", current: "failing") == .unfavorable)
        #expect(WatchDeltaFormatter.polarity(condition: nil, previous: "failing", current: "passing") == .favorable)
    }

    // MARK: - Answers That Point (⌘F)

    @Test("PointingPassageRanker only treats real questions as pointing queries and requires multi-term coverage")
    func pointingPassageRankerRegressions() {
        let passages = [
            "John Appleseed founded the company in 2012 with three engineers.",
            "Standard shipping is free on all domestic orders over $50 and arrives in 3-5 business days.",
            "Returns are accepted within 30 days of delivery for unused items in original packaging.",
            "Rate limits enforce 100 requests per minute per API key, with exponential retry backoff up to 5 attempts.",
        ]

        // Real questions qualify; plain names, error codes, and typos do NOT!
        #expect(PointingPassageRanker.isQuestionOrIntentQuery("is shipping free", literalMatchCount: 0) == true)
        #expect(PointingPassageRanker.isQuestionOrIntentQuery("retry limit?", literalMatchCount: 0) == true)
        #expect(PointingPassageRanker.isQuestionOrIntentQuery("john smith", literalMatchCount: 0) == false)
        #expect(PointingPassageRanker.isQuestionOrIntentQuery("ECONNRESET retry", literalMatchCount: 0) == false)
        #expect(PointingPassageRanker.isQuestionOrIntentQuery("free shpping", literalMatchCount: 0) == false)
        #expect(PointingPassageRanker.isQuestionOrIntentQuery("shipping", literalMatchCount: 2) == false)

        let indexed = passages.enumerated().map { (index: $0.offset, text: $0.element) }
        // Multi-term coverage ensures "john smith" never false-matches "John Appleseed"!
        #expect(PointingPassageRanker.rank(query: "john smith", passages: indexed).isEmpty)

        let shippingHits = PointingPassageRanker.rank(query: "is shipping free", passages: indexed)
        #expect(shippingHits.first?.index == 1)

        let retryHits = PointingPassageRanker.rank(query: "what's the retry limit", passages: indexed)
        #expect(retryHits.first?.index == 3)
    }

    // MARK: - Conservative Reversibility & TTL Undo Ledger

    @Test("ActionReversibilityClassifier conservatively gates real-world checkout, payment, social, and GitHub commit labels")
    func reversibilityClassifierRegressions() {
        let mustGate = [
            "Place your order", "Confirm and pay", "Request to book",
            "Pay $49.00", "Pay invoice", "Void invoice", "Refund",
            "Send reply", "Reply", "Reply all", "Comment", "Add comment",
            "Approve and merge", "Close issue", "Close pull request",
            "Delete branch", "Mark as spam", "Report", "Block user",
            "Archive", "Discard", "Cancel order", "Leave channel", "Confirm", "Accept"
        ]
        for label in mustGate {
            #expect(ActionReversibilityClassifier.classify(actionLabel: label).requiresCommitGate, "Expected commit gate for '\(label)'")
        }
        #expect(ActionReversibilityClassifier.classify(actionLabel: "Apply", httpMethod: "POST", isFormSubmit: true).requiresCommitGate)
        #expect(ActionReversibilityClassifier.classify(actionLabel: "Next", httpMethod: "DELETE").requiresCommitGate)

        #expect(ActionReversibilityClassifier.classify(actionLabel: "Filter by open", httpMethod: "GET") == .reversible)
        #expect(ActionReversibilityClassifier.classify(actionLabel: "Download invoice", httpMethod: "GET") == .reversible)
        #expect(ActionReversibilityClassifier.classify(actionLabel: "Export CSV", httpMethod: "GET") == .reversible)
    }

    @Test("AgentUndoLedger expires stale entries, invalidates navigateBack on unrelated navigation, and keeps unhideElement")
    func agentUndoLedgerLifecycle() {
        var ledger = AgentUndoLedger()
        let tabA = UUID()
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)

        ledger.record(AgentUndoEntry(tabID: tabA, source: .agent, summary: "typing search", kind: .restoreInputValue(ref: "e12", previousValue: "old"), timestamp: t0))
        ledger.record(AgentUndoEntry(tabID: tabA, source: .agent, summary: "navigation", kind: .navigateBack(previousURL: "https://a.example", navigatedURL: "https://b.example"), timestamp: t0))
        ledger.record(AgentUndoEntry(tabID: tabA, source: .human, summary: "hide element", kind: .unhideElement(host: "a.example", selector: ".banner"), timestamp: t0))

        // Navigating to an unrelated URL C invalidates both restoreInputValue AND stale navigateBack, preserving unhideElement.
        ledger.invalidateEntriesOnNavigation(forTab: tabA, preserveNavigatedURL: "https://c.example")
        #expect(ledger.peekLast(forTab: tabA, agentOnly: true, now: t0.addingTimeInterval(10)) == nil)
        #expect(ledger.peekLast(forTab: tabA, agentOnly: false, now: t0.addingTimeInterval(10))?.summary == "hide element")

        // TTL expiry (>180s) prevents old entries from firing unexpectedly later.
        #expect(ledger.peekLast(forTab: tabA, agentOnly: false, now: t0.addingTimeInterval(300)) == nil)
    }

    // MARK: - Site Verbs Safety & Scoring

    @Test("SiteVerbTracker rejects bare/dynamic selectors, destructive labels, Private Spaces, and scopes by pathPrefix")
    func siteVerbSafetyAndScoping() {
        var tracker = SiteVerbTracker()
        // Bare tag selector & React dynamic ID must be rejected.
        tracker.recordAction(host: "github.com", path: "/pulls", label: "Export CSV", selectorHint: "button", isPrivate: false)
        tracker.recordAction(host: "github.com", path: "/pulls", label: "Export CSV", selectorHint: "#:r3:", isPrivate: false)
        #expect(tracker.verbsByID.isEmpty)

        // Destructive/commit verbs must never be learned automatically.
        for _ in 0..<4 {
            tracker.recordAction(host: "amazon.com", path: "/checkout", label: "Place your order", selectorHint: "#place-order", isPrivate: false)
        }
        #expect(tracker.promotedVerbs(forHost: "amazon.com", path: "/checkout").isEmpty)

        // Private Space is skipped.
        for _ in 0..<3 {
            tracker.recordAction(host: "dashboard.stripe.com", path: "/invoices", label: "Download invoice", selectorHint: "#dl-inv", isPrivate: true)
        }
        #expect(tracker.promotedVerbs(forHost: "dashboard.stripe.com", path: "/invoices").isEmpty)

        // Safe strong selector promotes at 3 repetitions and stays scoped to /invoices.
        for _ in 0..<3 {
            tracker.recordAction(host: "dashboard.stripe.com", path: "/invoices/123", label: "Download invoice", selectorHint: "#dl-inv", isPrivate: false)
        }
        let onInvoices = tracker.promotedVerbs(forHost: "dashboard.stripe.com", path: "/invoices/456")
        #expect(onInvoices.count == 1)
        #expect(tracker.promotedVerbs(forHost: "dashboard.stripe.com", path: "/settings").isEmpty)

        tracker.dismissVerb(id: onInvoices[0].id)
        #expect(tracker.promotedVerbs(forHost: "dashboard.stripe.com", path: "/invoices/456").isEmpty)
    }

    // MARK: - Tabs Remember Why, Safe Archive Trail, Clear History & Command Bar Ranking

    @Test("BrowserStore protects pinned/dirty tabs in archiveTrail, wipes visit memory on clearHistory, sanitizes whyOpened, and never lets Site Verbs hijack site-name queries")
    @MainActor
    func storeSafetyAndCommandBarRegressions() {
        let store = BrowserStore.sample(includeSampleRemoteDevices: false)
        let space = store.spaces[0].id

        var pinnedRoot = store.openTab(url: URL(string: "https://mail.google.com/mail/u/0/#inbox")!, title: "Inbox (1,234) – alex@corp.com – Gmail", space: space)
        pinnedRoot.kind = .pinned
        if let idx = store.tabs.firstIndex(where: { $0.id == pinnedRoot.id }) { store.tabs[idx].kind = .pinned }

        let child1 = store.openTab(url: URL(string: "https://stripe.com/docs/webhooks")!, title: "Stripe Docs", space: space)
        store.recordTabProvenance(tabID: child1.id, originTabID: pinnedRoot.id, whyOpened: "webhook retries")
        let child2 = store.openTab(url: URL(string: "https://stripe.com/docs/api")!, title: "API Reference", space: space)
        store.recordTabProvenance(tabID: child2.id, originTabID: child1.id, whyOpened: "From Inbox (1,234) – alex@corp.com – Gmail")

        // PII (email + unread count) is stripped from whyOpened.
        let storedChild2 = store.tab(child2.id)
        #expect(storedChild2?.whyOpened?.contains("alex@corp.com") == false)
        #expect(storedChild2?.whyOpened?.contains("1,234") == false)

        // Mark child2 dirty -> archiveTrail MUST protect both pinnedRoot and dirty child2!
        if let idx = store.tabs.firstIndex(where: { $0.id == child2.id }) { store.tabs[idx].hasDirtyForm = true }
        let archivedIDs = store.archiveTrail(for: child1.id)
        #expect(archivedIDs == [child1.id])
        #expect(store.tab(pinnedRoot.id)?.archivedAt == nil)
        #expect(store.tab(child2.id)?.archivedAt == nil)
        #expect(store.tab(child1.id)?.isHibernated == true)
        // Archived tab is pushed onto recentlyClosed so ⌘⇧T (`reopenLastClosedTab`) brings it right back.
        let reopened = store.reopenLastClosedTab()
        #expect(reopened?.urlString == child1.urlString)

        // Site Verb ranking: typing "github.com" must NEVER beat navigating to github.com!
        let ghTab = store.openTab(url: URL(string: "https://github.com/pulls")!, title: "Pull Requests", space: space)
        store.selectTab(ghTab.id)
        for _ in 0..<3 {
            store.siteVerbTracker.recordAction(host: "github.com", path: "/pulls", label: "Export CSV", selectorHint: "#export-csv", isPrivate: false)
        }
        let ghResults = store.rankCommandBar(query: "github.com", scope: .all)
        if case .command(let cmdID, _)? = ghResults.first?.kind {
            #expect(!cmdID.hasPrefix("site-verb:"), "Typing github.com must never select a site verb as top result")
        }

        // Clear History wipes pageVisitMemory AND siteVerbTracker!
        store.pageVisitMemory.recordVisit(
            urlString: "https://github.com/pulls",
            scrollY: 500,
            viewportHeight: 800,
            blocks: [("Some long content block that qualifies for hashing.", "")],
            isPrivate: false
        )
        _ = store.clearHistory(spaceID: nil)
        #expect(store.pageVisitMemory.snapshotsByURL.isEmpty)
        #expect(store.siteVerbTracker.verbsByID.isEmpty)
    }
}
