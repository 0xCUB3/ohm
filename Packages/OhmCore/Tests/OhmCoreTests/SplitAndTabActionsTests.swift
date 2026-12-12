import Foundation
import Testing
@testable import OhmCore

@Suite("SplitPairingGate")
struct SplitPairingGateTests {
    @Test("A malformed or unfocused pair is dropped on init")
    func initNormalizes() {
        #expect(!SplitPairingGate(active: 1, primary: 2, secondary: 2).split)
        #expect(!SplitPairingGate(active: 3, primary: 1, secondary: 2).split)
        #expect(!SplitPairingGate(active: 0, primary: 1, secondary: 2).split)
        let gate = SplitPairingGate(active: 2, primary: 1, secondary: 2)
        #expect(gate.split && gate.primary == 1 && gate.secondary == 2 && gate.active == 2)
    }

    @Test("Drop side places the dragged tab left or right of the focused tab")
    func dropSide() {
        var leading = SplitPairingGate(active: 1, primary: 0, secondary: 0)
        leading.open(dragged: 2, leading: true, replacing: 0)
        #expect(leading.split && leading.primary == 2 && leading.secondary == 1 && leading.active == 1)

        var trailing = SplitPairingGate(active: 1, primary: 0, secondary: 0)
        trailing.open(dragged: 2, leading: false, replacing: 0)
        #expect(trailing.split && trailing.primary == 1 && trailing.secondary == 2)
    }

    @Test("A tab never pairs with itself")
    func noSelfPair() {
        var gate = SplitPairingGate(active: 1, primary: 0, secondary: 0)
        gate.open(dragged: 1, leading: true, replacing: 0)
        #expect(!gate.split && gate.primary == 0 && gate.secondary == 0)
        var split = SplitPairingGate(active: 1, primary: 1, secondary: 2)
        split.open(dragged: 1, leading: false, replacing: 2)
        #expect(split.primary != split.secondary)
    }

    @Test("Dropping a pane on the opposite side swaps; the same side is a no-op")
    func swapAndNoop() {
        var gate = SplitPairingGate(active: 1, primary: 1, secondary: 2)
        gate.open(dragged: 1, leading: false, replacing: 0)
        #expect(gate.primary == 2 && gate.secondary == 1 && gate.active == 1)
        gate.open(dragged: 1, leading: false, replacing: 0)
        #expect(gate.primary == 2 && gate.secondary == 1)
        gate.open(dragged: 1, leading: true, replacing: 0)
        #expect(gate.primary == 1 && gate.secondary == 2)
    }

    @Test("Replacing a pane keeps the other, moving focus only when the focused pane is replaced")
    func replace() {
        var gate = SplitPairingGate(active: 1, primary: 1, secondary: 2)
        gate.open(dragged: 3, leading: true, replacing: 2)
        #expect(gate.primary == 1 && gate.secondary == 3 && gate.active == 1)
        gate.open(dragged: 4, leading: true, replacing: 1)
        #expect(gate.primary == 4 && gate.secondary == 3 && gate.active == 4)
    }

    @Test("Closing a pane focuses the survivor; closing elsewhere follows the successor")
    func close() {
        var gate = SplitPairingGate(active: 1, primary: 1, secondary: 2)
        gate.close(closing: 1, successor: 5)
        #expect(!gate.split && gate.active == 2 && gate.primary == 0 && gate.secondary == 0)

        var kept = SplitPairingGate(active: 2, primary: 1, secondary: 2)
        kept.close(closing: 7, successor: 2)
        #expect(kept.split && kept.active == 2)

        var last = SplitPairingGate(active: 1, primary: 0, secondary: 0)
        last.close(closing: 1, successor: 0)
        #expect(last.active == 0)
    }

    @Test("Selecting outside the pair or ending leaves split view with the focus kept")
    func selectAndEnd() {
        var gate = SplitPairingGate(active: 1, primary: 1, secondary: 2)
        gate.select(selected: 2)
        #expect(gate.split && gate.active == 2)
        gate.select(selected: 3)
        #expect(!gate.split && gate.active == 3)

        var ended = SplitPairingGate(active: 2, primary: 1, secondary: 2)
        ended.end()
        #expect(!ended.split && ended.active == 2)
    }
}

@Suite("AgentDoorGate")
struct AgentDoorGateTests {
    private func openDoor(authorization: Int) -> AgentDoorGate {
        var gate = AgentDoorGate()
        gate.setDoor(enabled: true)
        let ok1 = gate.connect()
        #expect(ok1)
        gate.authorize(decision: authorization)
        return gate
    }

    @Test("A closed door accepts no connection and dispatches nothing")
    func closedDoor() {
        var gate = AgentDoorGate()
        gate.authorize(decision: 2)
        let ok2 = gate.connect()
        #expect(!ok2)
        let ok3 = gate.dispatch()
        #expect(!ok3)

        var open = openDoor(authorization: 2)
        let ok4 = open.dispatch()
        #expect(ok4)
        open.setDoor(enabled: false)
        #expect(open.activeConnections == 0 && !open.lastDispatchAllowed)
        let ok5 = open.dispatch()
        #expect(!ok5)
    }

    @Test("Dispatch needs once or always consent; denied blocks and disconnects")
    func consent() {
        var unknown = openDoor(authorization: 0)
        #expect(unknown.activeConnections == 1)
        let ok6 = unknown.dispatch()
        #expect(!ok6)

        var once = openDoor(authorization: 1)
        let ok7 = once.dispatch()
        #expect(ok7)
        once.disconnect()
        #expect(once.authorization == 0)
        let ok8 = once.connect()
        #expect(ok8)
        let ok9 = once.dispatch()
        #expect(!ok9)

        var denied = openDoor(authorization: 3)
        #expect(denied.activeConnections == 0)
        let ok10 = denied.connect()
        #expect(!ok10)
        let ok11 = denied.dispatch()
        #expect(!ok11)
    }

    @Test("Private Space blocks dispatch")
    func privateSpace() {
        var gate = openDoor(authorization: 2)
        gate.setPrivateSpace(active: true)
        let ok12 = gate.dispatch()
        #expect(!ok12)
        gate.setPrivateSpace(active: false)
        let ok13 = gate.dispatch()
        #expect(ok13)
    }

    @Test("Kill drops connections and blocks until re-authorized; revokeAll forgets consent")
    func killAndRevoke() {
        var gate = openDoor(authorization: 2)
        let ok14 = gate.dispatch()
        #expect(ok14)
        gate.userKill()
        #expect(gate.activeConnections == 0 && gate.sessionKilled)
        let ok15 = gate.connect()
        #expect(!ok15)
        let ok16 = gate.dispatch()
        #expect(!ok16)
        gate.authorize(decision: 2)
        let ok17 = gate.connect()
        #expect(ok17)
        let ok18 = gate.dispatch()
        #expect(ok18)

        gate.revokeAll()
        #expect(gate.authorization == 0 && gate.activeConnections == 0)
        let ok19 = gate.connect()
        #expect(!ok19)
        gate.authorize(decision: 1)
        let ok20 = gate.connect()
        let ok21 = gate.dispatch()
        #expect(ok20 && ok21)
    }
}

@MainActor
@Suite("BrowserStore split, rename, mute, and quick reopen")
struct SplitAndTabActionsTests {
    /// One Space with tabs A, B, C, D (A active) and a second Space "Other" holding O.
    @MainActor struct Fixture {
        let store = BrowserStore()
        let space: UUID
        let other: UUID
        let a, b, c, d, o: BrowserTab

        init() {
            space = store.activeSpaceID
            let base = Date(timeIntervalSince1970: 1_000_000)
            a = BrowserTab(spaceID: space, title: "A", urlString: "https://a.test/", lastActiveAt: base)
            b = BrowserTab(spaceID: space, title: "B", urlString: "https://b.test/", lastActiveAt: base)
            c = BrowserTab(spaceID: space, title: "C", urlString: "https://c.test/", lastActiveAt: base)
            d = BrowserTab(spaceID: space, title: "D", urlString: "https://d.test/", lastActiveAt: base)
            let otherSpace = BrowserSpace(profileID: store.profiles[0].id, name: "Other", symbolName: "star", tint: .sage)
            other = otherSpace.id
            o = BrowserTab(spaceID: other, title: "O", urlString: "https://o.test/", lastActiveAt: base)
            store.spaces.append(otherSpace)
            store.tabs = [a, b, c, d, o]
            store.activeTabIDBySpace = [space: a.id, other: o.id]
        }

        var split: SplitSession? { store.splitSessionBySpace[space] }
    }

    @Test("openInSplit keeps the old one-argument behavior: focused tab left, dropped tab right")
    func defaultTrailing() {
        let f = Fixture()
        f.store.openInSplit(f.b.id)
        #expect(f.split?.primaryTabID == f.a.id && f.split?.secondaryTabID == f.b.id)
        #expect(f.store.activeTab?.id == f.a.id)
    }

    @Test("Leading drop puts the dragged tab left and the active tab right")
    func leadingDrop() {
        let f = Fixture()
        f.store.openInSplit(f.b.id, side: .leading)
        #expect(f.split?.primaryTabID == f.b.id && f.split?.secondaryTabID == f.a.id)
    }

    @Test("Dropping a pane on the other side swaps, keeping the ratio")
    func swapOnDrop() {
        let f = Fixture()
        f.store.openInSplit(f.b.id)
        f.store.setSplitRatio(0.3)
        f.store.openInSplit(f.a.id, side: .trailing)
        #expect(f.split?.primaryTabID == f.b.id && f.split?.secondaryTabID == f.a.id)
        #expect(f.split?.splitRatio == 0.3)
    }

    @Test("Replacing a pane keeps the other one; the active tab follows a replaced focused pane")
    func replacePane() {
        let f = Fixture()
        f.store.openInSplit(f.b.id)
        f.store.openInSplit(f.c.id, replacing: f.b.id)
        #expect(f.split?.primaryTabID == f.a.id && f.split?.secondaryTabID == f.c.id)
        #expect(f.store.activeTab?.id == f.a.id)
        f.store.openInSplit(f.d.id, side: .leading, replacing: f.a.id)
        #expect(f.split?.primaryTabID == f.d.id && f.split?.secondaryTabID == f.c.id)
        #expect(f.store.activeTab?.id == f.d.id)
    }

    @Test("Self-pairs and tabs from other Spaces are ignored")
    func refusals() {
        let f = Fixture()
        f.store.openInSplit(f.a.id)
        #expect(f.split == nil)
        f.store.openInSplit(f.o.id)
        #expect(f.split == nil)
    }

    @Test("Ratio clamps to 0.2...0.8, equalize resets, endSplit keeps the focused tab")
    func ratioAndEnd() {
        let f = Fixture()
        f.store.setSplitRatio(0.6)
        #expect(f.split == nil)
        f.store.openInSplit(f.b.id)
        f.store.setSplitRatio(0.05)
        #expect(f.split?.splitRatio == 0.2)
        f.store.setSplitRatio(0.95)
        #expect(f.split?.splitRatio == 0.8)
        f.store.setSplitRatio(.nan)
        #expect(f.split?.splitRatio == 0.8)
        f.store.equalizeSplit()
        #expect(f.split?.splitRatio == 0.5)
        f.store.selectTab(f.b.id)
        f.store.endSplit()
        #expect(f.split == nil)
        #expect(f.store.activeTab?.id == f.b.id)
    }

    @Test("Closing a split pane focuses the other pane, not the strip neighbor")
    func closePaneFocusesSurvivor() {
        let f = Fixture()
        f.store.selectTab(f.c.id)
        f.store.openInSplit(f.a.id, side: .leading)
        f.store.closeTab(f.c.id)
        #expect(f.split == nil)
        #expect(f.store.activeTab?.id == f.a.id)
    }

    @Test("A newly opened tab takes focus and leaves split view instead of hiding behind the pair")
    func newTabLeavesSplit() {
        let f = Fixture()
        f.store.openInSplit(f.b.id)
        let opened = f.store.openTab(url: URL(string: "https://new.test/")!)
        #expect(f.split == nil)
        #expect(f.store.activeTab?.id == opened.id)
    }

    @Test("openURLInSplit pairs the new tab on the requested side and focuses it")
    func openURLSide() {
        let f = Fixture()
        let created = f.store.openURLInSplit(URL(string: "https://new.test/")!, side: .leading)
        #expect(f.split?.primaryTabID == created.id && f.split?.secondaryTabID == f.a.id)
        #expect(f.store.activeTab?.id == created.id)
        let viaString = f.store.openURLInSplit("https://two.test/", title: "Two")
        #expect(f.split?.primaryTabID == created.id && f.split?.secondaryTabID == viaString.id)
    }

    @Test("MRU other tab prefers the most recent, then the nearest neighbor")
    func mruOther() {
        let f = Fixture()
        #expect(f.store.mostRecentlyUsedOtherTabID() == f.b.id)
        f.store.selectTab(f.c.id, now: Date(timeIntervalSince1970: 2_000_000))
        #expect(f.store.mostRecentlyUsedOtherTabID() == f.b.id)
        f.store.selectTab(f.d.id, now: Date(timeIntervalSince1970: 3_000_000))
        #expect(f.store.mostRecentlyUsedOtherTabID() == f.c.id)
        #expect(f.store.mostRecentlyUsedOtherTabID(in: f.other) == nil)
    }

    @Test("moveTabToSpace(select: false) files the tab away without switching Spaces")
    func moveWithoutSelecting() {
        let f = Fixture()
        f.store.openInSplit(f.b.id)
        f.store.moveTabToSpace(f.a.id, to: f.other, select: false)
        #expect(f.store.activeSpaceID == f.space)
        #expect(f.store.tab(f.a.id)?.spaceID == f.other)
        #expect(f.split == nil)
        #expect(f.store.activeTab?.id == f.b.id)
        #expect(f.store.activeTabIDBySpace[f.other] == f.o.id)

        f.store.moveTabToSpace(f.c.id, to: f.other)
        #expect(f.store.activeSpaceID == f.other)
        #expect(f.store.activeTab?.id == f.c.id)
    }

    @Test("renameTab trims, resets on blank, and displayTitle falls back to the page title")
    func rename() throws {
        let f = Fixture()
        f.store.renameTab(f.a.id, customTitle: "  Inbox  ")
        #expect(f.store.tab(f.a.id)?.customTitle == "Inbox")
        #expect(f.store.tab(f.a.id)?.displayTitle == "Inbox")
        #expect(f.store.tab(f.a.id)?.title == "A")
        f.store.renameTab(f.a.id, customTitle: "   ")
        #expect(f.store.tab(f.a.id)?.customTitle == nil)
        #expect(f.store.tab(f.a.id)?.displayTitle == "A")
        f.store.renameTab(f.a.id, customTitle: "X")
        f.store.renameTab(f.a.id, customTitle: nil)
        #expect(f.store.tab(f.a.id)?.customTitle == nil)

        // Saved tabs from before customTitle still decode.
        var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(f.a)) as! [String: Any]
        json.removeValue(forKey: "customTitle")
        let decoded = try JSONDecoder().decode(BrowserTab.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(decoded.customTitle == nil && decoded.displayTitle == "A")
    }

    @Test("muteOtherTabs mutes audible tabs anywhere, else the rest of the active Space")
    func muteOthers() {
        let f = Fixture()
        f.store.tabs[1].isPlayingAudio = true
        f.store.tabs[4].isPlayingAudio = true
        f.store.tabs[0].isPlayingAudio = true
        #expect(f.store.muteOtherTabs(except: f.a.id) == 2)
        #expect(f.store.tab(f.b.id)?.isMuted == true && f.store.tab(f.o.id)?.isMuted == true)
        #expect(f.store.tab(f.a.id)?.isMuted == false && f.store.tab(f.c.id)?.isMuted == false)

        #expect(f.store.muteOtherTabs(except: f.a.id) == 2)
        #expect(f.store.tab(f.c.id)?.isMuted == true && f.store.tab(f.d.id)?.isMuted == true)
        #expect(f.store.muteOtherTabs(except: f.a.id) == 0)
    }

    @Test("Quick reopen works once, only within the window, and only for the last closed tab")
    func quickReopen() {
        let f = Fixture()
        let t0 = Date(timeIntervalSince1970: 5_000_000)
        #expect(f.store.reopenLastClosedTabIfRecent(now: t0) == nil)
        f.store.closeTab(f.b.id, now: t0)
        #expect(f.store.lastClosedTabAt == t0)
        #expect(f.store.reopenLastClosedTabIfRecent(now: t0.addingTimeInterval(9)) == nil)
        #expect(f.store.reopenLastClosedTabIfRecent(within: 10, now: t0.addingTimeInterval(9))?.id == f.b.id)
        #expect(f.store.lastClosedTabAt == nil)
        #expect(f.store.reopenLastClosedTabIfRecent(now: t0.addingTimeInterval(9)) == nil)

        f.store.closeTab(f.c.id, now: t0)
        f.store.clearRecentlyClosed()
        #expect(f.store.lastClosedTabAt == nil)
        #expect(f.store.reopenLastClosedTabIfRecent(now: t0) == nil)
    }
}
