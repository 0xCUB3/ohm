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
        XCTAssertNil(model.openRequestedRun())
        XCTAssertEqual(ask.notificationDestination, target)
        let local = UUID()
        ask.threads.append(
            BrowserAskThread(
                id: local, title: "", hostDeviceID: target.hostDeviceID,
                remoteSessionID: target.sessionID, spaceID: space.id))
        let origin = model.openRequestedRun()
        XCTAssertEqual(ask.notificationDestination, target)
        let unlocked = await model.spaceAccess.unlock(try XCTUnwrap(fixture.browser.spaceModel(space.id)))
        XCTAssertTrue(unlocked)
        XCTAssertNil(model.openRequestedRun(from: origin))
        XCTAssertEqual(model.stage, .chat(local))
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
        ask.threads = []
        ask.notificationDestination = target
        model.askOhm()
        XCTAssertNil(ask.notificationDestination)
        XCTAssertTrue(ask.threads.isEmpty, "A new chat is kept only once something was said in it.")

        ask.threads = [
            BrowserAskThread(
                id: UUID(), title: "", hostDeviceID: target.hostDeviceID,
                remoteSessionID: target.sessionID, spaceID: locked.id)
        ]
        ask.notificationDestination = target
        let origin = model.openRequestedRun()
        XCTAssertEqual(origin, home.id)
        model.followSelection()
        XCTAssertEqual(fixture.browser.selectedSpaceID, locked.id)
        XCTAssertEqual(ask.notificationDestination, target)
        model.selectSpace(home.id)
        model.followSelection()
        XCTAssertNil(ask.notificationDestination)
        XCTAssertNil(model.openRequestedRun(from: origin))
        XCTAssertEqual(fixture.browser.selectedSpaceID, home.id)
        await host.shutdown()
    }

    /// The feed spans every Space, so a run that lives in a locked one, or that read a page of it, must show nowhere.
    func testARunThatTouchesALockedSpaceShowsNowhere() async throws {
        let home = makeSpace(index: 65)
        var work = makeSpace(index: 66)
        work.settings.accessPolicy = .deviceOwnerAuthentication
        let (fixture, host, chats) = makeAsking(in: home, others: [work], chatCount: 1)
        let (model, ask) = (fixture.model, host.activate().ask)
        ask.isSpaceLocked = { id in fixture.browser.spaceModel(id).map(model.spaceAccess.isLocked) ?? false }
        let page = BrowserAskPageContext(link: nil, title: "Payroll", spaceID: work.id)
        let said = { (page: BrowserAskPageContext?) in
            [BrowserAskTurn(id: UUID(), prompt: "Hi", reply: "Hello", state: .done, attachedPage: page)]
        }
        let (own, reader) = (UUID(), UUID())
        ask.threads += [
            BrowserAskThread(id: own, title: "", turns: said(nil), spaceID: work.id),
            BrowserAskThread(id: reader, title: "", turns: said(page), spaceID: home.id),
        ]
        func shown() -> Set<UUID> { Set(AskFeed(in: ask, answered: []).recent.map(\.id)) }

        XCTAssertEqual(shown(), Set(chats))
        for run in [own, reader] {
            model.open(run: run)
            XCTAssertEqual(model.stage, .web(try XCTUnwrap(fixture.browser.shownTab?.id)))
            model.compose(to: run)
            XCTAssertNil(model.shownChat)
        }

        let unlocked = await model.spaceAccess.unlock(try XCTUnwrap(fixture.browser.spaceModel(work.id)))
        XCTAssertTrue(unlocked)
        XCTAssertEqual(shown(), Set(chats + [own, reader]))
        await host.shutdown()
    }

    /// A run of another Space shows over this one's page. What its prompts name and the links it opens stay in its own.
    func testARunOffersOnlyItsOwnSpacesTabsAndOpensItsLinksThere() async throws {
        var (home, work) = (makeSpace(index: 67), makeSpace(index: 68))
        let mine = TabState.Seed(
            id: UUID(fixed: 678), title: "Tides", url: URL(string: "https://tides.example"), placement: .current)
        let theirs = TabState.Seed(
            id: UUID(fixed: 688), title: "Tides at work", url: URL(string: "https://work.example"), placement: .current)
        home.tabs = [mine]
        work.tabs = [theirs]
        let (fixture, host, _) = makeAsking(in: home, others: [work], chatCount: 0)
        let (model, ask) = (fixture.model, host.activate().ask)
        let run = UUID()
        ask.threads = [
            BrowserAskThread(
                id: run, title: "", turns: [.init(id: UUID(), prompt: "Hi", reply: "Hello", state: .done)],
                spaceID: work.id)
        ]

        model.open(run: run)
        model.compose(to: run)
        model.askDraft = "Compare @Tides"
        XCTAssertEqual(model.mentionedTabs.map(\.id), [theirs.id])
        model.attachMentionedTab(mine.id)
        XCTAssertTrue(model.attachedTabs.isEmpty)
        XCTAssertEqual(model.askDraft, "Compare @Tides")
        model.attachMentionedTab(theirs.id)
        XCTAssertEqual(model.attachedTabs.map(\.id), [theirs.id])
        XCTAssertEqual(model.tabSources([mine.id, theirs.id]).map(\.id), [theirs.id])
        XCTAssertEqual(fixture.browser.shownTab?.id, mine.id, "Asking leaves the page as it is.")

        XCTAssertTrue(model.openLink(try XCTUnwrap(URL(string: "https://report.example/")), from: nil, of: run))
        XCTAssertEqual(fixture.browser.shownSpace?.id, work.id)
        let opened = try XCTUnwrap(fixture.browser.shownTab)
        XCTAssertEqual(opened.url, "https://report.example/")
        XCTAssertEqual(model.stage, .web(opened.id))
        XCTAssertEqual(model.pageRunID, run, "✦ on the page leads back to the run.")
        XCTAssertEqual(fixture.browser.spaceModel(home.id)?.tabs.models.map(\.id), [mine.id])
        await host.shutdown()
    }

    func testEachSpaceAndRunKeepsItsOwnDraft() async throws {
        var (home, work) = (makeSpace(index: 69), makeSpace(index: 70))
        work.settings.accessPolicy = .deviceOwnerAuthentication
        home.tabs.append(
            .init(id: UUID(fixed: 699), title: "", url: URL(string: "https://home.example"), placement: .current))
        let (fixture, host, chats) = makeAsking(in: home, others: [work], chatCount: 1)
        let (model, ask) = (fixture.model, host.activate().ask)
        model.followSelection()
        model.compose(to: nil)
        model.askDraft = "budget"
        model.compose(to: chats[0])
        XCTAssertEqual(model.askDraft, "")
        model.askDraft = "follow up"

        ask.setDraft("private words", for: work.id)
        model.selectSpace(work.id)
        model.followSelection()
        XCTAssertEqual(model.askDraft, "", "Its Space is locked.")
        model.askDraft = "replaced"
        XCTAssertEqual(ask.draft(for: work.id), "private words")

        model.selectSpace(home.id)
        model.followSelection()
        XCTAssertEqual(model.askDraft, "follow up")
        model.send(.search(address: "", inNewTab: false))
        model.send(.typedSearch("another"))
        model.askOhm()
        XCTAssertEqual(model.askDraft, "budget\n\nanother", "Words from the address field go to a new chat.")
        model.go(.page)
        model.send(.search(address: "", inNewTab: false))
        XCTAssertEqual(model.presentation.search?.text, "", "They don't wait there too.")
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

    func testBackPastATabsFirstPageClosesItAndShowsTheTabItCameFrom() async throws {
        let fixture = makeFixture(
            spaces: [makeSpace(index: 72)], selectedSpaceID: UUID(fixed: 722), startupBehavior: .lastActiveTab)
        let model = fixture.model
        model.prepareBrowser()
        let origin = try XCTUnwrap(fixture.browser.shownTab?.id)
        XCTAssertTrue(fixture.pages.openFromAsk(try XCTUnwrap(URL(string: "https://child.ohm.test/"))))
        model.go(.page)
        let child = try XCTUnwrap(fixture.browser.shownTab?.id)
        XCTAssertTrue(model.canStepBack)
        model.stepBack()
        try await waitUntil("the tab to close") { fixture.browser.shownTab?.id == origin }
        XCTAssertFalse(fixture.browser.openTabIDs.contains(child))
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

    /// Where a new chat runs is the Space's, so what one window chose holds in another that never heard of it.
    func testANewChatStaysOnTheDeviceChosenInAnyWindow() async throws {
        let space = makeSpace(index: 91)
        let (fixture, host, mac) = try makeLinked(in: space, local: CapturingAskBackend())
        let (model, ask) = (fixture.model, host.activate().ask)
        model.compose(to: nil)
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
        model.compose(to: nil)
        let origin = try XCTUnwrap(model.scratchpadOrigin)
        let key = OrbitAskScratchpadStore.Key(chatID: nil, turnID: nil)

        // The drawing is still rendering as the person moves on.
        model.selectSpace(away.id)
        model.followSelection()
        model.compose(to: nil)
        XCTAssertNotNil(model.scratchpadOrigin, "This Space could take one of its own.")
        XCTAssertFalse(model.sendScratchpad(image, key: key, from: origin))
        model.selectSpace(home.id)
        model.followSelection()
        model.compose(to: nil)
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
        model.compose(to: nil)
        model.askDraft = "/fork Try again"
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
