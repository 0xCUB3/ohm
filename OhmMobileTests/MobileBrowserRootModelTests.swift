import OhmCore
import OhmDeviceLink
import SwiftUI
import WebKit
import XCTest

@testable import OhmMobile

@MainActor
final class MobileBrowserRootModelTests: XCTestCase {
    func testNotificationWaitsForItsHostAndUnlockThenOpensTheLocalThread() async throws {
        var space = makeSpace(index: 51)
        space.settings.accessPolicy = .deviceOwnerAuthentication
        let fixture = makeFixture(spaces: [space], selectedSpaceID: space.id, startupBehavior: .lastActiveTab)
        let model = fixture.model
        let host = OhmIntelligenceHost { OhmIntelligence(local: { _, _ in nil }, hosting: { _, _ in nil }) }
        let ask = host.activate().ask
        ask.isSpaceLocked = { id in fixture.browser.spaceModel(id).map(model.spaceAccess.isLocked) ?? false }
        let target = AgentNotificationDestination(hostDeviceID: UUID(), sessionID: UUID())
        ask.notificationDestination = target
        ask.threads = [
            BrowserAskThread(
                id: UUID(), title: "", hostDeviceID: UUID(),
                remoteSessionID: target.sessionID, spaceID: space.id)
        ]
        model.prepareBrowser()
        model.ohm = host
        model.sceneDidChange(to: .active)
        model.reconcileChat()
        model.openRequestedChat()
        XCTAssertEqual(ask.notificationDestination, target)
        let local = UUID()
        ask.threads.append(
            BrowserAskThread(
                id: local, title: "", hostDeviceID: target.hostDeviceID,
                remoteSessionID: target.sessionID, spaceID: space.id))
        model.openRequestedChat()
        XCTAssertEqual(ask.notificationDestination, target)
        let unlocked = await model.spaceAccess.unlock(try XCTUnwrap(fixture.browser.spaceModel(space.id)))
        XCTAssertTrue(unlocked)
        model.openRequestedChat()
        XCTAssertEqual(model.shownChat?.id, local)
        XCTAssertNil(ask.notificationDestination)
        await host.shutdown()
    }

    func testLeavingALockedNotificationOrStartingANewChatCancelsTheTap() async {
        var locked = makeSpace(index: 61)
        locked.settings.accessPolicy = .deviceOwnerAuthentication
        let home = makeSpace(index: 62)
        let fixture = makeFixture(spaces: [home, locked], selectedSpaceID: home.id, startupBehavior: .lastActiveTab)
        let model = fixture.model
        let host = OhmIntelligenceHost { OhmIntelligence(local: { _, _ in nil }, hosting: { _, _ in nil }) }
        let ask = host.activate().ask
        ask.isSpaceLocked = { id in fixture.browser.spaceModel(id).map(model.spaceAccess.isLocked) ?? false }
        model.ohm = host
        model.prepareBrowser()
        model.sceneDidChange(to: .active)
        let target = AgentNotificationDestination(hostDeviceID: UUID(), sessionID: UUID())
        ask.notificationDestination = target
        model.goTo(.new)
        XCTAssertNil(ask.notificationDestination)

        ask.threads = [
            BrowserAskThread(
                id: UUID(), title: "", hostDeviceID: target.hostDeviceID,
                remoteSessionID: target.sessionID, spaceID: locked.id)
        ]
        ask.notificationDestination = target
        model.openRequestedChat()
        model.followSelection()
        XCTAssertEqual(fixture.browser.selectedSpaceID, locked.id)
        XCTAssertEqual(ask.notificationDestination, target)
        model.selectSpace(home.id)
        model.followSelection()
        XCTAssertNil(ask.notificationDestination)
        model.openRequestedChat()
        XCTAssertEqual(fixture.browser.selectedSpaceID, home.id)
        await host.shutdown()
    }

    func testBackAndSettlingLeadToTheListAndSettlingFromHomeLeadsNowhere() async throws {
        let space = makeSpace(index: 63)
        let (fixture, host, chats) = makeAsking(in: space, chatCount: 3)
        let model = fixture.model
        let home = try XCTUnwrap(fixture.browser.shownTab?.id)

        model.showAsk(.chat(chats[0]))
        XCTAssertEqual(model.askPath, [.chat(chats[0])])
        model.goTo(.list)
        XCTAssertEqual(model.askPath, [])
        XCTAssertNil(model.presentation.threadID)
        XCTAssertEqual(host.activate().ask.threads.count, 3, "Going back starts no chat.")

        model.showAsk(.chat(chats[0]))
        model.perform(.settle, on: try XCTUnwrap(model.shownChat))
        XCTAssertEqual(model.presentation.conversation?.place, .list)

        model.showAsk(.chat(chats[1]))
        model.leaveAsk()
        XCTAssertEqual(fixture.browser.shownTab?.id, home)
        let settled = try XCTUnwrap(host.activate().ask.thread(chats[1]))
        model.perform(.settle, on: settled)
        XCTAssertEqual(host.activate().ask.thread(chats[1])?.isSettled, true)
        XCTAssertEqual(fixture.browser.shownTab?.id, home)
        XCTAssertEqual(model.presentation.conversation?.place, .chat(chats[1]))

        model.isWide = true
        model.showAsk(.chat(chats[2]))
        model.perform(.settle, on: try XCTUnwrap(model.shownChat))
        XCTAssertEqual(model.presentation.conversation?.place, .new, "Beside the list nothing is left to go to.")
        await host.shutdown()
    }

    func testAChatShowsOnlyInItsOwnSpace() async throws {
        let home = makeSpace(index: 65)
        let (fixture, host, chats) = makeAsking(in: home, others: [makeSpace(index: 66)], chatCount: 1)
        let model = fixture.model
        let elsewhere = UUID()
        host.activate().ask.threads.append(
            BrowserAskThread(id: elsewhere, title: "", spaceID: UUID(fixed: 662)))

        model.showAsk(.chat(chats[0]))
        model.goTo(.chat(elsewhere))
        XCTAssertEqual(model.shownChat?.id, chats[0], "Another Space's chat must never open here.")

        model.showAsk(.chat(elsewhere))
        XCTAssertEqual(fixture.browser.shownSpace?.id, UUID(fixed: 662))
        XCTAssertEqual(model.shownChat?.id, elsewhere)
        model.selectSpace(home.id)
        model.followSelection()
        XCTAssertEqual(model.shownChat?.id, chats[0])
        await host.shutdown()
    }

    /// The stage over the real stores: a run opens over the page without changing the tab, and locking a Space it
    /// touches takes it away.
    func testTheStageKeepsThePageUnderARunAndLetsGoOfALockedSpacesRun() async throws {
        let home = makeSpace(index: 73)
        var work = makeSpace(index: 74)
        work.settings.accessPolicy = .deviceOwnerAuthentication
        let (fixture, host, chats) = makeAsking(in: home, others: [work], chatCount: 1)
        let model = fixture.model
        let ask = host.activate().ask
        ask.isSpaceLocked = { id in fixture.browser.spaceModel(id).map(model.spaceAccess.isLocked) ?? false }
        let page = try XCTUnwrap(fixture.browser.shownTab?.id)
        let workRun = UUID()
        ask.threads.append(BrowserAskThread(id: workRun, title: "", spaceID: work.id))
        XCTAssertEqual(model.stage, .web(page))

        model.go(.agents)
        XCTAssertEqual(model.stage, .agents)
        ask.bindThread(chats[0], toTab: page)
        model.go(.page)
        model.go(.agents)
        XCTAssertEqual(model.stage, .chat(chats[0]), "The page has a run of its own now.")
        model.go(.drive(chats[0]))
        XCTAssertEqual(model.stage, .chat(chats[0]), "A run on this device has no screen to drive.")

        model.go(.chat(workRun))
        XCTAssertEqual(model.stage, .chat(chats[0]), "Its Space is locked.")
        let unlocked = await model.spaceAccess.unlock(try XCTUnwrap(fixture.browser.spaceModel(work.id)))
        XCTAssertTrue(unlocked)
        model.go(.chat(workRun))
        XCTAssertEqual(model.stage, .chat(workRun))
        XCTAssertEqual(fixture.browser.shownTab?.id, page, "Another Space's run leaves the page as it is.")
        model.spaceAccess.lock(work.id)
        model.followSelection()
        XCTAssertEqual(model.stage, .agents)
        model.go(.back)
        XCTAssertEqual(model.stage, .web(page))
        await host.shutdown()
    }

    func testAskAboutAPagePrefersItsChatAndLeavingGoesBackToThePage() async throws {
        var space = makeSpace(index: 64)
        let page = TabState.Seed(
            id: UUID(fixed: 649), title: "Tides", url: URL(string: "https://tides.example/today"), placement: .current)
        space.tabs.append(page)
        let (fixture, host, chats) = makeAsking(in: space, chatCount: 2)
        let model = fixture.model
        let ask = host.activate().ask

        model.showAsk(attaching: page.id)
        XCTAssertEqual(model.presentation.conversation?.place, .new)
        XCTAssertEqual(model.askPageContext?.tabID, page.id)
        XCTAssertTrue(model.attachesPage)
        model.leaveAsk()
        XCTAssertEqual(fixture.browser.shownTab?.id, page.id)

        ask.bindThread(chats[1], toTab: page.id)
        model.showAsk(attaching: page.id)
        XCTAssertEqual(model.shownChat?.id, chats[1])

        model.showAsk(.chat(chats[0]))
        XCTAssertNil(model.askPageContext, "A chat about no page takes none along.")

        let window = MobileBrowserCommandContext(
            model: model, transientBrowsing: BrowserTransientBrowsingCoordinator(),
            layoutDirection: .leftToRight, toggleSidebar: {}, togglePrivateBrowsing: {}, openInPrivateBrowsing: nil)
        let toggle = try XCTUnwrap(MobileBrowserCommand.all[.toggleAskPanel])
        toggle.run(window)
        XCTAssertEqual(fixture.browser.shownTab?.id, page.id)
        toggle.run(window)
        XCTAssertEqual(model.shownChat?.id, chats[0], "Ask comes back where it was.")
        await host.shutdown()
    }

    func testShowAgentsOpensMostUrgentThreadWithoutAttachingOrFocusAndTogglesBack() async throws {
        var space = makeSpace(index: 67)
        let page = TabState.Seed(
            id: UUID(fixed: 679), title: "Notes", url: URL(string: "https://notes.example"), placement: .current)
        space.tabs.append(page)
        let (fixture, host, chats) = makeAsking(in: space, chatCount: 3)
        let model = fixture.model
        let ask = host.activate().ask

        // chats[0] = unreadDone (rank 3), chats[1] = unread failed (rank 2), chats[2] = running (rank 1)
        ask.threads[0].hasUnread = true
        ask.threads[1].turns = [.init(id: UUID(), prompt: "Run", reply: "", state: .failed("boom"))]
        ask.threads[1].hasUnread = true
        ask.threads[2].turns = [.init(id: UUID(), prompt: "Work", reply: "", state: .running)]
        // Refresh shellStatusSummaries snapshot
        let updated = ask.threads
        ask.threads = updated

        // Start on the web page tab (makeFixture selects the Space's first tab, the Start Page).
        model.selectTab(page.id)
        model.followSelection()
        XCTAssertEqual(model.presentation.stage, .page(page.id))

        model.showAgents()
        XCTAssertEqual(model.presentation.stage, .agents)
        XCTAssertEqual(model.shownChat?.id, chats[2], "Most urgent running thread opens first.")
        XCTAssertNil(model.askPageContext, "showAgents must not attach the current page.")
        XCTAssertFalse(model.presentation.promptWantsFocus, "showAgents must not force the keyboard up.")
        XCTAssertFalse(model.presentation.showsAgentsBeside)

        // Calling showAgents again while on .agents returns to the previous web page.
        model.showAgents()
        XCTAssertEqual(fixture.browser.shownTab?.id, page.id)
        XCTAssertEqual(model.presentation.stage, .page(page.id))

        // With no threads needing attention or active, falls back to a new chat without attaching.
        ask.threads = []
        model.showAgents()
        XCTAssertEqual(model.presentation.stage, .agents)
        XCTAssertEqual(model.presentation.conversation?.place, .new)
        XCTAssertNil(model.askPageContext)
        XCTAssertFalse(model.presentation.promptWantsFocus)
        await host.shutdown()
    }

    func testAskAboutPageSplitsSidePanelOnWideAndNavigatesOnCompact() async throws {
        var space = makeSpace(index: 68)
        let page = TabState.Seed(
            id: UUID(fixed: 689), title: "Spec", url: URL(string: "https://spec.example"), placement: .current)
        space.tabs.append(page)
        let (fixture, host, _) = makeAsking(in: space, chatCount: 0)
        let model = fixture.model

        // Start on the web page tab (makeFixture selects the Space's first tab, the Start Page).
        model.selectTab(page.id)
        model.followSelection()

        // Wide (iPad): keeps the page visible and opens the side panel.
        model.isWide = true
        model.askAboutPage()
        XCTAssertEqual(model.presentation.stage, .page(page.id))
        XCTAssertEqual(fixture.browser.shownTab?.id, page.id)
        XCTAssertTrue(model.presentation.showsAgentsBeside)
        XCTAssertEqual(model.askPageContext?.tabID, page.id)
        XCTAssertTrue(model.attachesPage)

        // Compact (iPhone): navigates to Agents with page context attached.
        model.isWide = false
        model.send(.setAgentsBeside(false))
        model.askAboutPage()
        XCTAssertEqual(model.presentation.stage, .agents)
        XCTAssertFalse(model.presentation.showsAgentsBeside)
        XCTAssertEqual(model.askPageContext?.tabID, page.id)
        XCTAssertTrue(model.attachesPage)
        await host.shutdown()
    }

    func testFirstTimeNewChatFocusesComposerWithoutPersistingBlankChatAndInPlaceSwitchSkipsPageSelect() async throws {
        var space = makeSpace(index: 69)
        let page = TabState.Seed(
            id: UUID(fixed: 699), title: "Guide", url: URL(string: "https://guide.example"), placement: .current)
        space.tabs.append(page)
        let fixture = makeFixture(spaces: [space], selectedSpaceID: space.id, startupBehavior: .lastActiveTab)
        let model = fixture.model
        let host = OhmIntelligenceHost {
            OhmIntelligence(local: { _, _ in CapturingAskBackend() }, hosting: { _, _ in nil })
        }
        let ask = host.activate().ask
        ask.isSpaceLocked = { _ in false }
        let chatA = UUID()
        let chatB = UUID()
        ask.threads = [
            BrowserAskThread(
                id: chatA, title: "A", turns: [.init(id: UUID(), prompt: "Hi", reply: "One", state: .done)],
                spaceID: space.id),
            BrowserAskThread(
                id: chatB, title: "B", turns: [.init(id: UUID(), prompt: "Hey", reply: "Two", state: .done)],
                spaceID: space.id),
        ]
        model.ohm = host
        model.prepareBrowser()
        model.sceneDidChange(to: .active)

        // Before followSelection() runs, presentation.conversation is nil.
        XCTAssertNil(model.presentation.conversation)
        model.startNewChat()
        XCTAssertEqual(model.presentation.stage, .agents)
        XCTAssertEqual(model.presentation.conversation?.place, .new)
        XCTAssertTrue(model.presentation.promptWantsFocus, "First-time New Chat must request keyboard focus.")
        XCTAssertEqual(ask.threads.count, 2, "New Chat must not persist a blank thread before first send.")

        // Switching chats while already inside Agents must not re-run pages.select().
        model.selectTab(page.id)
        let webTabPage = try XCTUnwrap(fixture.pages.residentPage(ofTab: page.id))
        model.showAsk(.chat(chatA))
        webTabPage.setCredentialAccessEnabled(false)
        model.showAsk(.chat(chatB))
        XCTAssertEqual(model.shownChat?.id, chatB)
        XCTAssertFalse(
            webTabPage.isCredentialAccessEnabled,
            "Switching chats while already on Agents must skip pages.select() credential reconciliation.")

        // Calling startNewChat() inside Agents stays on .agents, clears to .new, and focuses the composer.
        model.send(.promptWantsFocus(false))
        model.startNewChat()
        XCTAssertEqual(model.presentation.stage, .agents)
        XCTAssertEqual(model.presentation.conversation?.place, .new)
        XCTAssertTrue(model.presentation.promptWantsFocus)
        XCTAssertEqual(ask.threads.count, 2)

        // Calling startNewChat() while showing Agents beside a page on iPad stays in the side panel.
        model.leaveAsk()
        model.isWide = true
        model.askAboutPage(tabID: page.id)
        XCTAssertTrue(model.showsAgentsBeside)
        model.send(.promptWantsFocus(false))
        model.startNewChat()
        XCTAssertTrue(model.showsAgentsBeside)
        XCTAssertEqual(model.presentation.stage, .page(page.id))
        XCTAssertEqual(model.presentation.conversation?.place, .new)
        XCTAssertTrue(model.presentation.promptWantsFocus)
        XCTAssertEqual(ask.threads.count, 2)

        // Without any paired Mac or local backend, New Chat must not request keyboard focus.
        let offlineHost = OhmIntelligenceHost { OhmIntelligence(local: { _, _ in nil }, hosting: { _, _ in nil }) }
        offlineHost.activate().ask.isSpaceLocked = { _ in false }
        model.ohm = offlineHost
        model.send(.promptWantsFocus(false))
        model.startNewChat()
        XCTAssertFalse(model.presentation.promptWantsFocus)
        await host.shutdown()
        await offlineHost.shutdown()
    }

    /// Agents sits right after the tab the person came from in the swipe rail,
    /// returns to that origin tab on swipe-back or leave, clears its origin on
    /// direct tab switches, stays hidden in locked or private spaces, and toggles
    /// the side panel on regular-width iPad.
    func testAgentsSwipeNeighborOrderAndWideToggle() async throws {
        var space = makeSpace(index: 70)
        let pinned = TabState.Seed(
            id: UUID(fixed: 700), title: "Pinned", url: URL(string: "https://pinned.example"), placement: .pinned)
        let first = TabState.Seed(
            id: UUID(fixed: 701), title: "First", url: URL(string: "https://first.example"), placement: .current)
        let second = TabState.Seed(
            id: UUID(fixed: 702), title: "Second", url: URL(string: "https://second.example"), placement: .current)
        space.tabs = [pinned, first, second]
        let (fixture, host, _) = makeAsking(in: space, chatCount: 1)
        let model = fixture.model

        model.selectTab(first.id)
        model.followSelection()
        model.showAsk()
        let askID = try XCTUnwrap(fixture.browser.shownTab?.id)
        XCTAssertEqual(fixture.browser.shownTab?.nativeView, .ask)
        XCTAssertEqual(model.neighboringTabs.map(\.id), [first.id, askID, second.id])

        // Swiping back moves cleanly from Agents to its origin tab.
        XCTAssertTrue(model.showNeighbor(-1))
        XCTAssertEqual(fixture.browser.shownTab?.id, first.id)
        XCTAssertEqual(model.presentation.stage, .page(first.id))

        // Swiping forward again returns to Agents right beside the origin tab.
        XCTAssertTrue(model.showNeighbor(1))
        XCTAssertEqual(fixture.browser.shownTab?.id, askID)
        XCTAssertEqual(model.presentation.stage, .agents)

        // Entering Agents from a pinned tab keeps that pinned tab directly before Agents.
        model.selectTab(pinned.id)
        model.followSelection()
        model.showAsk()
        XCTAssertEqual(model.neighboringTabs.suffix(2).map(\.id), [pinned.id, askID])
        XCTAssertTrue(model.showNeighbor(-1))
        XCTAssertEqual(fixture.browser.shownTab?.id, pinned.id)
        XCTAssertEqual(model.presentation.stage, .page(pinned.id))

        // Direct tab selection drops the temporary Agents neighbor slot.
        model.selectTab(second.id)
        model.followSelection()
        XCTAssertEqual(model.neighboringTabs.map(\.id), [first.id, second.id])

        // Regular-width iPad toggles the Agents side panel without hijacking an unrelated chat's page context,
        // whereas askAboutPage() explicitly attaches the current webpage.
        model.isWide = true
        model.showAgents()
        XCTAssertTrue(model.showsAgentsBeside)
        XCTAssertEqual(model.presentation.stage, .page(second.id))
        XCTAssertNil(
            model.askPageContext,
            "Generic showAgents() must not attach the current page to an unrelated chat."
        )
        model.showAgents()
        XCTAssertFalse(model.showsAgentsBeside)

        model.askAboutPage()
        XCTAssertTrue(model.showsAgentsBeside)
        XCTAssertEqual(model.askPageContext?.tabID, second.id)
        XCTAssertTrue(model.attachesPage)
        await host.shutdown()
    }

    /// Unified `stepBack()` and `canEdgeStepBack` route consistently across
    /// child webpages opened from Agents (closing the child and returning to
    /// chat when WebKit has no history), subagent chats (returning to parent
    /// before leaving Agents), and native WebKit history precedence.
    func testUnifiedStepBackHandlesSubagentParentAgentsOriginAndCoreOnlyWebBack() async throws {
        var space = makeSpace(index: 72)
        let origin = TabState.Seed(
            id: UUID(fixed: 721), title: "Origin", url: URL(string: "https://origin.example"), placement: .current)
        space.tabs = [origin]
        let (fixture, host, chats) = makeAsking(in: space, chatCount: 1)
        let model = fixture.model
        let ask = host.activate().ask

        // Subagent child chat returns to its parent chat first, then leaves Agents to origin webpage.
        let parentID = chats[0]
        let childID = UUID()
        ask.threads.append(
            BrowserAskThread(
                id: childID, title: "Subagent", turns: [.init(id: UUID(), prompt: "Go", reply: "Done", state: .done)],
                spaceID: space.id, parentThreadID: parentID))

        model.selectTab(origin.id)
        model.followSelection()
        model.showAsk(.chat(childID))
        XCTAssertTrue(model.canStepBack)
        XCTAssertTrue(model.canEdgeStepBack)
        XCTAssertEqual(model.agentsParentChat?.id, parentID)

        model.stepBack()
        XCTAssertEqual(model.shownChat?.id, parentID)
        XCTAssertNil(model.agentsParentChat)
        XCTAssertTrue(model.isOnAgentsStage)

        // Side chats also resolve `agentsParentChat` so edge-back steps back to their parent rather than leaving Agents.
        let sideChatID = UUID()
        var sidePage = BrowserAskPageContext(link: nil, title: "Parent", spaceID: space.id)
        sidePage.side = BrowserAskSideContext(chatID: parentID, spaceIDs: [space.id], excerpt: "Hi")
        let sideChat = BrowserAskThread(
            id: sideChatID, title: "Side Chat",
            turns: [.init(id: UUID(), prompt: "Aside", reply: "Here", state: .done, attachedPage: sidePage)],
            spaceID: space.id)
        ask.threads.append(sideChat)
        model.showAsk(.chat(sideChatID))
        XCTAssertEqual(model.agentsParentChat?.id, parentID)
        model.stepBack()
        XCTAssertEqual(model.shownChat?.id, parentID)
        XCTAssertNil(model.agentsParentChat)

        model.stepBack()
        XCTAssertEqual(fixture.browser.shownTab?.id, origin.id)
        XCTAssertFalse(model.isOnAgentsStage)

        // Opening a link from Agents creates a child tab whose core Back closes it and returns to Agents,
        // and `canEdgeStepBack` activates because WebKit itself has no back history yet.
        model.showAsk(.chat(parentID))
        let askTabID = try XCTUnwrap(fixture.browser.shownTab?.id)
        XCTAssertTrue(fixture.pages.openFromAsk(try XCTUnwrap(URL(string: "https://child.ohm.test/"))))
        model.followSelection()
        let childTabID = try XCTUnwrap(fixture.browser.shownTab?.id)
        XCTAssertNotEqual(childTabID, askTabID)
        let childPage = try XCTUnwrap(model.selectedPage)
        XCTAssertTrue(childPage.live.canGoBack)
        XCTAssertFalse(childPage.webView.canGoBack)
        XCTAssertTrue(model.canStepBack)
        XCTAssertTrue(model.canEdgeStepBack)

        model.stepBack()
        try await waitUntil("child tab closed back to Agents", timeout: .seconds(5)) {
            fixture.browser.shownTab?.id == askTabID
        }
        XCTAssertFalse(fixture.browser.openTabIDs.contains(childTabID))
        await host.shutdown()
    }

    /// Cancelling an interrupted pinch/bar drag never opens Tab Overview, and
    /// resigning active immediately after an accidental drag-open reverts the
    /// overview so returning to the app lands back on the webpage.
    func testSceneDeactivationCancelsDragAndRevertsRecentDragOpenedOverview() {
        var space = makeSpace(index: 71)
        let tab = TabState.Seed(
            id: UUID(fixed: 711), title: "Home", url: URL(string: "https://home.example"), placement: .current)
        space.tabs = [tab]
        let fixture = makeFixture(spaces: [space], selectedSpaceID: space.id, startupBehavior: .lastActiveTab)
        let model = fixture.model
        model.prepareBrowser()
        model.sceneDidChange(to: .active)

        let overview = model.overview
        overview.drag.window = CGSize(width: 393, height: 852)

        // Interrupted upward drag cancels instead of opening Tab Overview.
        overview.drag.move(by: CGSize(width: 0, height: -220), canLift: true, canShow: { _ in false })
        overview.drag.cancel()
        XCTAssertEqual(overview.phase, .closed)
        XCTAssertNil(model.switcherSide)

        // A drag-triggered open immediately followed by scene deactivation reverts.
        overview.open(side: .tabs, fromDrag: true)
        XCTAssertTrue(overview.phase.isOpenOrOpening)
        XCTAssertEqual(model.switcherSide, .tabs)
        overview.cancelForSceneDeactivation()
        XCTAssertEqual(overview.phase, .closed)
        XCTAssertNil(model.switcherSide)

        // An intentional button-triggered open stays open across deactivation.
        overview.open(side: .tabs, fromDrag: false)
        XCTAssertTrue(overview.phase.isOpenOrOpening)
        overview.cancelForSceneDeactivation()
        XCTAssertTrue(overview.phase.isOpenOrOpening)
        XCTAssertEqual(model.switcherSide, .tabs)
    }

    func testMissingNotificationChatClearsTheRequestAndShowsANotice() async {
        let previous = MobileAgentRuns.current
        let answer = AgentAnswerIntent.answer
        let stop = AgentStopIntent.stop
        defer {
            MobileAgentRuns.current = previous
            AgentAnswerIntent.answer = answer
            AgentStopIntent.stop = stop
        }
        let host = OhmIntelligenceHost { OhmIntelligence(local: { _, _ in nil }, hosting: { _, _ in nil }) }
        let ask = host.activate().ask
        let runs = MobileAgentRuns(ohm: host, isIsolated: true, usesCloud: { false }, requiresUnlocking: { _ in false })
        let notices = BrowserNotices()
        BrowserNoticeCenter.shared.register(notices, isFocused: { true })
        await runs.open(.init(hostDeviceID: nil, sessionID: UUID()))
        XCTAssertNil(ask.notificationDestination)
        XCTAssertNotNil(notices.shown)
        await host.shutdown()
    }

    func testLockingHidesTheRetainedPageFromCommandsBeforeReconciliation() async throws {
        var space = makeSpace(index: 52)
        space.settings.accessPolicy = .deviceOwnerAuthentication
        let fixture = makeFixture(
            spaces: [space], selectedSpaceID: space.id,
            startupBehavior: .lastActiveTab
        )
        let access = fixture.model.spaceAccess
        let unlocked = await access.unlock(try XCTUnwrap(fixture.browser.spaceModel(space.id)))
        XCTAssertTrue(unlocked)
        fixture.model.prepareBrowser()
        let page = try XCTUnwrap(fixture.model.selectedPage)
        let session = fixture.browser.sessionSeed
        let window = MobileBrowserCommandContext(
            model: fixture.model, transientBrowsing: BrowserTransientBrowsingCoordinator(),
            layoutDirection: .leftToRight, toggleSidebar: {}, togglePrivateBrowsing: {}, openInPrivateBrowsing: nil)
        let find = try XCTUnwrap(MobileBrowserCommand.all[.findInPage])
        XCTAssertTrue(find.isEnabled(window))

        access.lock(space.id)
        find.run(window)

        XCTAssertTrue(fixture.pages.activePage === page)
        XCTAssertNil(fixture.model.selectedPage)
        XCTAssertFalse(find.isEnabled(window))
        XCTAssertFalse(page.find.isPresented)
        XCTAssertEqual(fixture.browser.sessionSeed, session)

        let unlockedAgain = await access.unlock(try XCTUnwrap(fixture.browser.spaceModel(space.id)))
        XCTAssertTrue(unlockedAgain)
        XCTAssertTrue(fixture.model.selectedPage === page)
    }

    func testLockingTakesAwayAPageShownBeforeTheWindowWasReady() async throws {
        var space = makeSpace(index: 57)
        space.settings.accessPolicy = .deviceOwnerAuthentication
        let fixture = makeFixture(spaces: [space], selectedSpaceID: space.id, startupBehavior: .lastActiveTab)
        let access = fixture.model.spaceAccess
        let unlocked = await access.unlock(try XCTUnwrap(fixture.browser.spaceModel(space.id)))
        XCTAssertTrue(unlocked)
        // A link that opens the app shows its page before the window prepares.
        fixture.pages.select()
        XCTAssertNotNil(fixture.pages.activePage)
        XCTAssertFalse(fixture.model.hasPreparedBrowser)

        access.lock(space.id)
        fixture.model.selectionChanged()

        XCTAssertNil(fixture.pages.activePage)
    }

    func testSettingsNameNoSiteALockedSpacePaused() async throws {
        let open = makeSpace(index: 53)
        var locked = makeSpace(index: 54)
        locked.settings.accessPolicy = .deviceOwnerAuthentication
        let model = makeFixture(
            spaces: [open, locked], selectedSpaceID: open.id, startupBehavior: .lastActiveTab
        ).model
        let (browser, access) = (model.browser, model.spaceAccess)
        let unlocked = await access.unlock(try XCTUnwrap(browser.spaceModel(locked.id)))
        XCTAssertTrue(unlocked)
        for (space, host) in [(open.id, "open.example"), (locked.id, "locked.example")] {
            let origin = try XCTUnwrap(SiteOrigin(domainInput: host))
            try browser.core.send(SetSiteContentBlocking(spaceID: space, origin: origin, blocks: false))
        }
        let paused = { OrbitAdBlockerSettingsPane.pausedSites(of: browser, access: access).map(\.origin.host) }
        XCTAssertEqual(Set(paused()), ["open.example", "locked.example"])

        access.lock(locked.id)

        XCTAssertEqual(paused(), ["open.example"])
    }

    func testTabSearchAndAskNameNoTabOfALockedOrOtherSpace() async throws {
        var space = makeSpace(index: 55)
        space.settings.accessPolicy = .deviceOwnerAuthentication
        var other = makeSpace(index: 56)
        space.tabs = [
            .init(
                id: UUID(fixed: 551), title: "Tides", url: URL(string: "https://tides.example/today"),
                placement: .current)
        ]
        other.tabs = [
            .init(
                id: UUID(fixed: 561), title: "Tides", url: URL(string: "https://tides.example/elsewhere"),
                placement: .current)
        ]
        let model = makeFixture(
            spaces: [space, other], selectedSpaceID: space.id, startupBehavior: .lastActiveTab
        ).model
        let access = model.spaceAccess
        let mine = try XCTUnwrap(space.tabs.first)
        let theirs = try XCTUnwrap(other.tabs.first)
        let host = try XCTUnwrap(mine.url.flatMap(URL.init(string:))?.host())
        XCTAssertEqual(model.tabs(matching: host).map(\.id), [], "The Space starts locked.")
        XCTAssertEqual(model.tabSources([mine.id]).map(\.id), [])

        let unlocked = await access.unlock(try XCTUnwrap(model.browser.spaceModel(space.id)))
        XCTAssertTrue(unlocked)

        XCTAssertTrue(model.tabs(matching: host).contains { $0.id == mine.id })
        XCTAssertFalse(model.tabs(matching: "http").contains { $0.id == theirs.id })
        XCTAssertEqual(model.tabs(matching: "\(host) no-such-word").map(\.id), [])
        XCTAssertEqual(model.tabSources([mine.id, theirs.id]).map(\.id), [mine.id])

        access.lock(space.id)
        XCTAssertEqual(model.tabs(matching: host).map(\.id), [])
        XCTAssertEqual(model.tabSources([mine.id]).map(\.id), [])
    }

    func testAddressFieldSearchesOnlyTheSiteItsTextNamesUntilItLeaves() throws {
        let space = makeSpace(index: 71)
        let fixture = makeFixture(spaces: [space], selectedSpaceID: space.id, startupBehavior: .lastActiveTab)
        let model = fixture.model
        model.prepareBrowser()
        model.sceneDidChange(to: .active)
        let engine = OrbitPaletteSearchEngine()
        var field: OrbitMobileAddressSuggestions {
            OrbitMobileAddressSuggestions(
                model: model, search: model.presentation.search, engine: engine, completes: true, supportsSplit: false,
                toggleLayout: nil, togglePrivateBrowsing: {})
        }
        func rows() -> [OrbitMobileAddressSuggestions.Row] {
            field.refresh(now: true)
            return field.sections(with: nil).flatMap(\.rows)
        }

        model.send(.search(address: "", inNewTab: false))
        model.send(.typedSearch("youtube lofi"))
        XCTAssertEqual(rows().first?.title, "youtube lofi")
        XCTAssertTrue(rows().contains { $0.title == "Search YouTube for “lofi”" })
        XCTAssertFalse(field.enterSite())

        model.send(.typedSearch("youtube"))
        XCTAssertTrue(field.enterSite())
        XCTAssertEqual(model.presentation.search?.text, "")
        model.send(.typedSearch("lofi"))
        XCTAssertEqual(rows().map(\.title), ["Search YouTube for “lofi”"])
        model.send(.typedSearch(""))
        XCTAssertTrue(field.leaveSite())
        XCTAssertEqual(model.presentation.search?.text, "youtube")
        XCTAssertFalse(field.leaveSite())

        // Without results a site keeps its query from the default search.
        XCTAssertTrue(field.enterSite())
        model.send(.typedSearch("lofi"))
        try fixture.browser.core.send(SetSearchProviderEnabled(provider: .youTube, isEnabled: false))
        XCTAssertTrue(rows().isEmpty)
        field.openTyped(opening: .here)
        XCTAssertEqual(model.presentation.search?.isSubmitted, false)
        try fixture.browser.core.send(SetSearchProviderEnabled(provider: .youTube, isEnabled: true))
        field.leaveSite()

        // The core ranks what follows the notation, which is less than the field holds.
        model.send(.typedSearch("$yt cats"))
        try XCTUnwrap(rows().first { $0.title == "Search YouTube for “cats”" }).action(.here)
        XCTAssertNil(model.presentation.search)
        XCTAssertEqual(
            fixture.pages.activePage?.live.displayURL?.absoluteString,
            "https://www.youtube.com/results?search_query=cats")
    }

    func testAddressFieldCompletionAcceptsOnlyUnmodifiedRightArrowAtCollapsedEnd() {
        let text = "exam"
        let mid = text.index(text.startIndex, offsetBy: 2)
        let end = TextSelection(insertionPoint: text.endIndex)
        let accept: (KeyEquivalent, EventModifiers, TextSelection?, String, Bool, LayoutDirection) -> Bool =
            OrbitMobileAddressView.shouldAcceptCompletion(
                for:modifiers:selection:text:hasCompletion:layoutDirection:)

        XCTAssertTrue(accept(.rightArrow, [], end, text, true, .leftToRight))
        XCTAssertFalse(accept(.rightArrow, [], end, text, false, .leftToRight))
        XCTAssertFalse(accept(.leftArrow, [], end, text, true, .leftToRight))
        XCTAssertFalse(accept(.rightArrow, [], nil, text, true, .leftToRight))
        XCTAssertFalse(
            accept(.rightArrow, [], TextSelection(insertionPoint: text.startIndex), text, true, .leftToRight))
        XCTAssertFalse(accept(.rightArrow, [], TextSelection(insertionPoint: mid), text, true, .leftToRight))
        XCTAssertFalse(
            accept(.rightArrow, [], TextSelection(range: text.startIndex..<text.endIndex), text, true, .leftToRight))
        XCTAssertFalse(accept(.rightArrow, [], TextSelection(range: mid..<text.endIndex), text, true, .leftToRight))
        XCTAssertFalse(accept(.rightArrow, .shift, end, text, true, .leftToRight))
        XCTAssertFalse(accept(.rightArrow, .option, end, text, true, .leftToRight))
        XCTAssertFalse(accept(.rightArrow, .command, end, text, true, .leftToRight))
        XCTAssertFalse(accept(.rightArrow, .control, end, text, true, .leftToRight))
        XCTAssertFalse(accept(.rightArrow, [], end, text, true, .rightToLeft))

        let composed = "cafe\u{0301}"
        let lastChar = composed.index(before: composed.endIndex)
        XCTAssertTrue(
            accept(.rightArrow, [], TextSelection(insertionPoint: composed.endIndex), composed, true, .leftToRight))
        XCTAssertFalse(accept(.rightArrow, [], TextSelection(insertionPoint: lastChar), composed, true, .leftToRight))
    }

    func testCommandsGateContentBlockingOnSwitchAndSidebarOnWidth() throws {
        let space = makeSpace(index: 58)
        let fixture = makeFixture(spaces: [space], selectedSpaceID: space.id, startupBehavior: .lastActiveTab)
        fixture.model.prepareBrowser()
        let window = MobileBrowserCommandContext(
            model: fixture.model, transientBrowsing: BrowserTransientBrowsingCoordinator(),
            layoutDirection: .leftToRight, toggleSidebar: {}, togglePrivateBrowsing: {}, openInPrivateBrowsing: nil)

        XCTAssertNotNil(window.page)
        XCTAssertNil(window.blockingSwitch)
        let blocking = try XCTUnwrap(MobileBrowserCommand.all[.toggleContentBlocking])
        XCTAssertFalse(blocking.isAvailable(window))
        XCTAssertFalse(blocking.isEnabled(window))

        let sidebar = try XCTUnwrap(MobileBrowserCommand.all[.toggleSidebar])
        fixture.model.isWide = false
        XCTAssertFalse(sidebar.isAvailable(window))
        XCTAssertFalse(sidebar.isEnabled(window))

        fixture.model.isWide = true
        XCTAssertTrue(sidebar.isAvailable(window))
        XCTAssertTrue(sidebar.isEnabled(window))
    }

    /// Where a new chat runs is the Space's, so what one window chose holds in another that never heard of it.
    func testANewChatStaysOnTheDeviceChosenInAnyWindow() async throws {
        let space = makeSpace(index: 91)
        let (fixture, host, mac) = try makeLinked(in: space, local: CapturingAskBackend())
        let (model, ask) = (fixture.model, host.activate().ask)
        model.goTo(.new)
        XCTAssertEqual(model.presentation.conversation?.host, .usual)
        XCTAssertEqual(model.askMac?.id, mac, "Nobody chose, so the linked Mac has it.")

        ask.setFolder(AskFolder(), for: space.id)
        XCTAssertNil(model.askMac)
        XCTAssertEqual(model.askOrigin?.hostID, nil)
        let started = ask.startThread(
            in: space.id, on: model.askMac?.id, select: false, adoptsUnsavedComposer: true)
        XCTAssertNil(started.hostDeviceID)

        // A Mac that is gone is refused rather than swapped for the one that is left.
        ask.setFolder(AskFolder(hostID: UUID(), path: "/work"), for: space.id)
        XCTAssertNil(model.askMac)
        XCTAssertFalse(model.askTargetIsReachable)
        XCTAssertEqual(model.askProblems.count, 1)
        host.activate().deviceLink.bridge.detach(mac)
        await host.shutdown()
    }

    func testAScratchPadGoesOnlyWhereItWasDrawn() async throws {
        let (home, away) = (makeSpace(index: 92), makeSpace(index: 93))
        let (fixture, host, mac) = try makeLinked(in: home, others: [away])
        let (model, ask) = (fixture.model, host.activate().ask)
        let image = URL.temporaryDirectory.appending(path: "Handwriting.png")
        model.goTo(.new)
        let origin = try XCTUnwrap(model.scratchpadOrigin)
        let key = OrbitAskScratchpadStore.Key(chatID: nil, turnID: nil)

        // The drawing is still rendering as the person moves on.
        model.selectSpace(away.id)
        model.followSelection()
        model.goTo(.new)
        XCTAssertNotNil(model.scratchpadOrigin, "This Space could take one of its own.")
        XCTAssertFalse(model.sendScratchpad(image, key: key, from: origin))
        model.selectSpace(home.id)
        model.followSelection()
        model.goTo(.new)
        ask.setFolder(AskFolder(hostID: UUID()), for: home.id)
        XCTAssertFalse(model.sendScratchpad(image, key: key, from: origin))
        XCTAssertTrue(ask.threads.isEmpty)

        ask.setFolder(AskFolder(hostID: mac), for: home.id)
        XCTAssertTrue(model.sendScratchpad(image, key: key, from: origin))
        XCTAssertEqual(ask.threads.map(\.spaceID), [home.id])
        XCTAssertEqual(ask.threads.map(\.hostDeviceID), [mac])
        host.activate().deviceLink.bridge.detach(mac)
        await host.shutdown()
    }

    func testAFirstMessageThatForksIsRefusedAndKept() async throws {
        let space = makeSpace(index: 94)
        let (fixture, host, mac) = try makeLinked(in: space)
        let (model, ask) = (fixture.model, host.activate().ask)
        model.goTo(.new)
        model.send(.typedPrompt("/fork Try again"))
        XCTAssertTrue(model.canSendPrompt)
        model.sendPrompt()
        XCTAssertTrue(ask.threads.isEmpty)
        XCTAssertEqual(model.askDraft, "/fork Try again")
        XCTAssertNotNil(model.pages.notices.shown)
        host.activate().deviceLink.bridge.detach(mac)
        await host.shutdown()
    }

    /// A window on Space `space` of a device linked to one Mac, with no chats yet.
    private func makeLinked(
        in space: SpaceState.Seed, others: [SpaceState.Seed] = [], local: (any BrowserAskBackend)? = nil
    ) throws -> (MobileBrowserRootFixture, OhmIntelligenceHost, UUID) {
        let fixture = makeFixture(spaces: [space] + others, selectedSpaceID: space.id, startupBehavior: .lastActiveTab)
        let host = OhmIntelligenceHost { OhmIntelligence(local: { _, _ in local }, hosting: { _, _ in nil }) }
        let made = host.activate()
        made.ask.isSpaceLocked = { _ in false }
        made.ask.threads = []
        for id in made.ask.composers.keys { made.ask.composers[id] = nil }
        let mac = DeviceIdentity(name: "Mac", kind: .macDesktop)
        for old in made.deviceLink.pairedMacs { made.deviceLink.bridge.detach(old.id) }
        XCTAssertTrue(
            made.deviceLink.bridge.remember(
                LinkedDevice(
                    id: mac.deviceID, name: mac.name, kind: mac.kind, publicKeyFingerprint: mac.fingerprint,
                    publicKeyData: mac.publicKeyData, grantedScope: .approve)))
        fixture.model.ohm = host
        fixture.model.prepareBrowser()
        fixture.model.sceneDidChange(to: .active)
        return (fixture, host, mac.deviceID)
    }

    /// A window on Space `space`'s first tab, with chats of its own that ended.
    private func makeAsking(
        in space: SpaceState.Seed, others: [SpaceState.Seed] = [], chatCount: Int
    ) -> (MobileBrowserRootFixture, OhmIntelligenceHost, [UUID]) {
        let fixture = makeFixture(spaces: [space] + others, selectedSpaceID: space.id, startupBehavior: .lastActiveTab)
        let host = OhmIntelligenceHost { OhmIntelligence(local: { _, _ in nil }, hosting: { _, _ in nil }) }
        let ask = host.activate().ask
        ask.isSpaceLocked = { _ in false }
        let chats = (0..<chatCount).map { _ in UUID() }
        ask.threads = chats.map {
            BrowserAskThread(
                id: $0, title: "", turns: [.init(id: UUID(), prompt: "Hi", reply: "Hello", state: .done)],
                spaceID: space.id)
        }
        fixture.model.ohm = host
        fixture.model.prepareBrowser()
        fixture.model.sceneDidChange(to: .active)
        return (fixture, host, chats)
    }

    private func makeFixture(
        spaces: [SpaceState.Seed],
        selectedSpaceID: UUID,
        workspaceKind: WorkspaceKind = .persistent,
        startupBehavior: StartupBehavior
    ) -> MobileBrowserRootFixture {
        let browser = BrowserStore.hostingPages(
            SessionState.Seed(spaces: spaces),
            showing: selectedSpaceID,
            // Every Space shows its first tab, as a window restoring them would.
            tabs: Dictionary(
                uniqueKeysWithValues: spaces.compactMap { space in space.tabs.first.map { (space.id, $0.id) } }),
            workspaceKind: workspaceKind,
            core: .hostingPages(contentRuleLists: EmptyMobileRootContentRuleListProvider())
        )
        let pages = MobileBrowserPageStore(
            browser: browser,
            workspaceKind: workspaceKind,
            usesEphemeralWebsiteDataStores: true
        )
        let spaceAccess = BrowserSpaceAccessController(
            core: browser.core, authenticator: MobileRootDeviceAuthenticator())
        let model = MobileBrowserRootModel(
            browser: browser,
            pages: pages,
            spaceAccess: spaceAccess,
            windowState: nil,
            startupBehavior: startupBehavior
        )
        return MobileBrowserRootFixture(
            browser: browser,
            pages: pages,
            model: model
        )
    }

    private func makeSpace(index: Int) -> SpaceState.Seed {
        let tab = TabState.Seed.startPage(
            id: UUID(fixed: index * 10 + 1),
            placement: .current
        )
        return SpaceState.Seed(
            id: UUID(fixed: index * 10 + 2),
            profileID: UUID(fixed: index * 10 + 3),
            name: "Space \(index)",
            symbol: "circle",
            accent: .indigo,
            folders: [],
            tabs: [tab]
        )
    }

}

@MainActor
private struct MobileBrowserRootFixture {
    let browser: BrowserStore
    let pages: MobileBrowserPageStore
    let model: MobileBrowserRootModel
}

@MainActor
private final class EmptyMobileRootContentRuleListProvider:
    BrowserContentRuleListProviding
{
    func balancedRuleLists() async throws -> [WKContentRuleList] { [] }
}

@MainActor
private final class MobileRootDeviceAuthenticator: BrowserDeviceAuthenticating {
    func authenticate(reason: String) async throws -> Bool { true }
}
