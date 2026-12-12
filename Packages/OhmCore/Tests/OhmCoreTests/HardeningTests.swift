import Foundation
import Testing
@testable import OhmCore

/// Regression tests for BrowserStore edge cases found while auditing the proven state machines.
@Suite("BrowserStore hardening")
@MainActor
struct BrowserStoreHardeningTests {
    private let peek = URL(string: "https://peek.example/article")!

    private func store() -> (BrowserStore, personal: UUID, work: UUID, privateID: UUID) {
        let store = BrowserStore.sample(includeSampleRemoteDevices: false)
        return (store, store.spaces[0].id, store.spaces[1].id, store.spaces[2].id)
    }

    @Test("Locking or resigning closes a Private Space peek, and a locked Space refuses a new one")
    func peekNeverOutlivesLock() {
        let (store, _, _, privateID) = store()
        store.unlockPrivateSpace(privateID)
        store.selectSpace(privateID)
        store.openPeek(url: peek)
        #expect(store.peekURL == peek)

        store.lockPrivateSpaces()
        #expect(store.peekURL == nil)
        store.openPeek(url: peek)
        #expect(store.peekURL == nil)

        store.unlockPrivateSpace(privateID)
        store.openPeek(url: peek)
        store.resignActive()
        #expect(store.peekURL == nil)
        #expect(!store.privateSpaceGate.peekOpen)
    }

    @Test("Switching Space or tab closes the peek, so it never loads into another Space's data store")
    func peekClosesOnSpaceAndTabSwitch() throws {
        let (store, personal, work, _) = store()
        store.openPeek(url: peek)
        store.selectSpace(work)
        #expect(store.peekURL == nil)

        store.selectSpace(personal)
        store.openPeek(url: peek)
        store.selectTab(try #require(store.activeTab?.id))  // re-selecting the focused tab is not a switch
        #expect(store.peekURL == peek)
        let other = try #require(store.tabs.first { $0.spaceID == personal && $0.id != store.activeTab?.id })
        store.selectTab(other.id)
        #expect(store.peekURL == nil)
    }

    @Test("Every route into a Private Space drives PrivateSpaceGate, so the gate never reports a public Space")
    func gateFollowsEveryActiveSpaceChange() {
        let (store, personal, _, privateID) = store()
        let hidden = BrowserTab(spaceID: privateID, title: "Hidden", urlString: "https://hidden.example")
        store.tabs.append(hidden)

        store.selectTab(hidden.id)
        #expect(store.activeSpaceID == privateID)
        #expect(store.privateSpaceGate.isPrivate)
        #expect(store.privateSpaceGate.isLocked)
        #expect(!store.privateSpaceGate.exposed)

        store.selectSpace(personal)
        store.openTab(url: URL(string: "https://open.example")!, space: privateID)
        #expect(store.privateSpaceGate.isPrivate && store.privateSpaceGate.isLocked)

        let mover = store.openTab(url: URL(string: "https://move.example")!, space: personal)
        store.moveTabToSpace(mover.id, to: privateID)
        #expect(store.privateSpaceGate.isPrivate && store.privateSpaceGate.isLocked)
    }

    @Test("Moving a folder tab to another Space detaches it, so it stays visible in the sidebar")
    func moveDetachesFolderMembership() throws {
        let (store, personal, _, _) = store()
        let folderTab = try #require(store.tabs.first { $0.kind == .folder })
        store.moveTabToSpace(folderTab.id, to: personal)
        let moved = try #require(store.tab(folderTab.id))
        #expect(moved.parentFolderID == nil)
        #expect(moved.kind == .tab)
    }

    @Test("Reopening a tab whose folder is gone restores it as a plain tab; a live folder keeps it")
    func reopenNeverRestoresDanglingFolderReference() throws {
        let (store, _, _, _) = store()
        let folderTab = try #require(store.tabs.first { $0.kind == .folder })
        let folderID = try #require(folderTab.parentFolderID)

        store.closeTab(folderTab.id)
        let kept = try #require(store.reopenLastClosedTab())
        #expect(kept.parentFolderID == folderID && kept.kind == .folder)

        store.closeTab(folderTab.id)
        store.folders.removeAll { $0.id == folderID }
        let restored = try #require(store.reopenLastClosedTab())
        #expect(restored.parentFolderID == nil)
        #expect(restored.kind == .tab)
    }

    @Test("Ungrouping a folder turns its tabs back into plain tabs and removes the folder")
    func ungroupFolderKeepsTabsVisible() throws {
        let (store, _, work, _) = store()
        let folder = try #require(store.folders.first { $0.spaceID == work })
        let children = store.tabs.filter { $0.parentFolderID == folder.id }.map(\.id)
        #expect(!children.isEmpty)

        store.ungroupFolder(folder.id)
        #expect(!store.folders.contains { $0.id == folder.id })
        for id in children {
            #expect(store.tab(id)?.parentFolderID == nil)
            #expect(store.tab(id)?.kind == .tab)
        }
    }

    @Test("Closing tabs keeps the selection on a remaining tab with adjacent-successor semantics")
    func closeSelectionSemantics() throws {
        let (store, personal, _, _) = store()
        store.tabs.removeAll { $0.spaceID == personal }
        let ids = (0..<4).map { store.openTab(url: URL(string: "https://t\($0).example")!, space: personal).id }

        store.selectTab(ids[1])
        store.closeTab(ids[0])  // before the selection: same tab stays selected
        #expect(store.activeTabIDBySpace[personal] == ids[1])
        store.closeTab(ids[3])  // after the selection: no move
        #expect(store.activeTabIDBySpace[personal] == ids[1])
        store.closeTab(ids[1])  // active: the tab that slides into its slot
        #expect(store.activeTabIDBySpace[personal] == ids[2])
        store.closeTab(ids[2])  // last tab
        #expect(store.activeTabIDBySpace[personal] == nil)
    }

    @Test("ActiveTabSelection normalizes stale input and picks the left neighbor when the last tab closes")
    func activeTabSelectionModel() {
        var stale = ActiveTabSelection(count: 3, activeIndex: 9)
        #expect(stale.hasActive && stale.activeIndex == 0)
        stale.close(at: -1)
        #expect(stale.count == 3)

        var last = ActiveTabSelection(count: 3, activeIndex: 2)
        last.close(at: 2)
        #expect(last.activeIndex == 1 && last.count == 2)

        var only = ActiveTabSelection(count: 1, activeIndex: 0)
        only.close(at: 0)
        #expect(!only.hasActive && only.count == 0)
        #expect(!ActiveTabSelection(count: -2, activeIndex: 0).hasActive)
    }

    @Test("Inline math formats tiny, huge, and negative-zero results readably")
    func mathFormatting() {
        #expect(BrowserStore.evaluateMathExpression("0 * -1") == "0")
        #expect(BrowserStore.evaluateMathExpression("-1 / 10000000") == "-1e-07")
        #expect(BrowserStore.evaluateMathExpression("1 / 10000000") == "1e-07")
        #expect(BrowserStore.evaluateMathExpression("10^300") == "1e+300")
        #expect(BrowserStore.evaluateMathExpression("9^9^9") == nil)
        #expect(BrowserStore.evaluateMathExpression("(-8)^(1/3)") == nil)
        #expect(BrowserStore.evaluateMathExpression("1 / 3") == "0.333333")
        #expect(BrowserStore.evaluateMathExpression("2^53 + 1") == "9007199254740992")
        #expect(BrowserStore.evaluateMathExpression(String(repeating: "(", count: 40) + "1+1" + String(repeating: ")", count: 40)) == "2")
    }

    @Test("Command bar search ignores diacritics and case in both the query and the fields")
    func diacriticInsensitiveSearch() {
        let (store, personal, _, _) = store()
        store.tabs = [BrowserTab(spaceID: personal, title: "Café Müller", urlString: "https://cafe.example")]
        store.laterItems = []
        store.history = []
        #expect(store.rankCommandBar(query: "muller", scope: .tabs).first?.title == "Café Müller")
        #expect(store.rankCommandBar(query: "CAFÉ", scope: .tabs).first?.title == "Café Müller")
        #expect(store.rankCommandBar(query: "@tabs müll").first?.title == "Café Müller")
    }

    @Test("Go-to rows need a real host: no leading dot, empty label, or numeric TLD unless it is an IPv4 address")
    func navigableURLRejectsInvalidHosts() {
        let (store, _, _, _) = store()
        func goTo(_ query: String) -> String? {
            store.rankCommandBar(query: query).compactMap { if case .navigate(let url) = $0.kind { url } else { nil } }.first
        }
        #expect(goTo("example.com") == "https://example.com")
        #expect(goTo("192.168.1.10") == "https://192.168.1.10")
        #expect(goTo("example.com/a.b") == "https://example.com/a.b")
        #expect(goTo(".com") == nil)
        #expect(goTo("a..b") == nil)
        #expect(goTo("3.14") == nil)
        #expect(goTo("Café.fr") == "https://café.fr")
    }

    @Test("recordVisit cleans URLs, deduplicates recency-first, caps size, and ignores Private Space and non-HTTP URLs")
    func recordVisitBehavior() {
        let (store, personal, _, priv) = store()
        store.history.removeAll()
        store.recordVisit(title: "Secret", urlString: "https://secret.example/x", spaceID: priv)
        store.recordVisit(title: "Blank", urlString: "about:blank", spaceID: personal)
        store.recordVisit(title: "JS", urlString: "javascript:alert(1)", spaceID: personal)
        #expect(store.history.isEmpty)

        let t1 = Date(timeIntervalSince1970: 1_000)
        let t2 = Date(timeIntervalSince1970: 2_000)
        let t3 = Date(timeIntervalSince1970: 3_000)
        store.recordVisit(title: "Swift", urlString: "https://swift.org/?utm_source=hn", spaceID: personal, now: t1, maxEntries: 2)
        store.recordVisit(title: "WebKit", urlString: "https://webkit.org/", spaceID: personal, now: t2, maxEntries: 2)
        store.recordVisit(title: "Swift.org", urlString: "https://swift.org/", spaceID: personal, now: t3, maxEntries: 2)

        #expect(store.history.count == 2)
        #expect(store.history[0].urlString == "https://swift.org/")
        #expect(store.history[0].title == "Swift.org")
        #expect(store.history[0].visitCount == 2)
        #expect(store.history[0].lastVisit == t3)

        // Cap drops the oldest entry cleanly.
        store.recordVisit(title: "Rust", urlString: "https://rust-lang.org/", spaceID: personal, now: t3.addingTimeInterval(10), maxEntries: 2)
        #expect(store.history.count == 2)
        #expect(store.history.map(\.urlString) == ["https://rust-lang.org/", "https://swift.org/"])
    }
}

@Suite("Gate transitions that callers used to write by hand")
struct GateTransitionTests {
    @Test("HarnessLifecycleGate.finishChild frees one slot and never goes negative")
    func finishChild() {
        var gate = HarnessLifecycleGate(maxChildren: 1)
        gate.spawnChild()
        gate.spawnChild()
        #expect(gate.activeChildren == 1)
        gate.finishChild()
        gate.finishChild()
        #expect(gate.activeChildren == 0)
        gate.spawnChild()
        #expect(gate.activeChildren == 1)
    }
}
