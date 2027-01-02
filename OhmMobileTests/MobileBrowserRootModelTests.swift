import OhmCore
import OhmDeviceLink
import SwiftUI
import XCTest

@testable import OhmMobile

@MainActor
final class MobileBrowserRootModelTests: XCTestCase {
    func testNotificationWaitsForItsHostAndUnlockThenOpensTheLocalThread() async throws {
        let space = SpaceState.Seed.mobile(51, locked: true)
        let (model, ask) = asking(in: space)
        let target = AgentNotificationDestination(hostDeviceID: UUID(), sessionID: UUID())
        ask.notificationDestination = target
        ask.threads = [
            BrowserAskThread(
                id: UUID(), title: "", hostDeviceID: UUID(),
                remoteSessionID: target.sessionID, spaceID: space.id)
        ]
        XCTAssertNil(model.openRequestedRun())
        XCTAssertEqual(ask.notificationDestination, target)
        let local = UUID()
        ask.threads.append(
            BrowserAskThread(
                id: local, title: "", hostDeviceID: target.hostDeviceID,
                remoteSessionID: target.sessionID, spaceID: space.id))
        let origin = model.openRequestedRun()
        XCTAssertEqual(ask.notificationDestination, target)
        let unlocked = await model.spaceAccess.unlock(try XCTUnwrap(model.browser.spaceModel(space.id)))
        XCTAssertTrue(unlocked)
        XCTAssertNil(model.openRequestedRun(from: origin))
        XCTAssertEqual(model.stage, .chat(local))
        XCTAssertNil(ask.notificationDestination)
    }

    func testLeavingALockedNotificationOrStartingANewChatCancelsTheTap() {
        let locked = SpaceState.Seed.mobile(61, locked: true)
        let home = SpaceState.Seed.mobile(62)
        let (model, ask) = asking(in: home, others: [locked])
        let target = AgentNotificationDestination(hostDeviceID: UUID(), sessionID: UUID())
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
        XCTAssertEqual(model.browser.selectedSpaceID, locked.id)
        XCTAssertEqual(ask.notificationDestination, target)
        model.selectSpace(home.id)
        model.followSelection()
        XCTAssertNil(ask.notificationDestination)
        XCTAssertNil(model.openRequestedRun(from: origin))
        XCTAssertEqual(model.browser.selectedSpaceID, home.id)
    }

    /// The feed spans every Space, so a run that lives in a locked one, or that read a page of it, must show nowhere.
    func testARunThatTouchesALockedSpaceShowsNowhere() async throws {
        let (home, work) = (SpaceState.Seed.mobile(65), SpaceState.Seed.mobile(66, locked: true))
        let (model, ask) = asking(in: home, others: [work])
        let page = BrowserAskPageContext(link: nil, title: "Payroll", spaceID: work.id)
        let tab = try XCTUnwrap(model.browser.shownTab?.id)
        let said = { (page: BrowserAskPageContext?) in
            [BrowserAskTurn(id: UUID(), prompt: "Hi", reply: "Hello", state: .done, attachedPage: page)]
        }
        let (visible, own, reader) = (UUID(), UUID(), UUID())
        ask.threads = [
            BrowserAskThread(id: visible, title: "", turns: said(nil), spaceID: home.id),
            BrowserAskThread(id: own, title: "", turns: said(nil), spaceID: work.id),
            BrowserAskThread(id: reader, title: "", turns: said(page), spaceID: home.id),
        ]
        func shown() -> Set<UUID> { Set(AskFeed(in: ask, answered: []).recent.map(\.id)) }

        XCTAssertEqual(shown(), [visible])
        for run in [own, reader] {
            model.open(run: run)
            XCTAssertEqual(model.stage, .web(tab))
            model.compose(to: run)
            XCTAssertNil(model.shownChat)
        }

        model.go(.agents)
        XCTAssertEqual(model.stage, .agents)
        ask.bindThread(visible, toTab: tab)
        model.go(.page)
        model.go(.agents)
        XCTAssertEqual(model.stage, .chat(visible))
        model.go(.drive(visible))
        XCTAssertEqual(model.stage, .chat(visible), "A local run has no screen to drive.")
        model.go(.chat(own))
        XCTAssertEqual(model.stage, .chat(visible), "The other Space is locked.")

        let unlocked = await model.spaceAccess.unlock(try XCTUnwrap(model.browser.spaceModel(work.id)))
        XCTAssertTrue(unlocked)
        XCTAssertEqual(shown(), [visible, own, reader])
        model.go(.chat(own))
        XCTAssertEqual(model.stage, .chat(own))
        XCTAssertEqual(model.browser.shownTab?.id, tab)
        model.compose(to: own)
        model.askDraft = "Payroll"
        model.spaceAccess.lock(work.id)
        XCTAssertEqual(model.askDraft, "")
        model.askDraft = "Overwrite"
        XCTAssertEqual(ask.draft(for: own), "Payroll")
        model.followSelection()
        XCTAssertEqual(model.stage, .agents)
        model.go(.back)
        XCTAssertEqual(model.stage, .web(tab))
    }

    /// A run of another Space shows over this one's page. What its prompts name and the links it opens stay in its own.
    func testARunOffersOnlyItsOwnSpacesTabsAndOpensItsLinksThere() async throws {
        let mine = TabState.Seed(
            id: UUID(fixed: 678), title: "Tides", url: URL(string: "https://tides.example"), placement: .current)
        let theirs = TabState.Seed(
            id: UUID(fixed: 688), title: "Tides at work", url: URL(string: "https://work.example"), placement: .current)
        let home = SpaceState.Seed.mobile(67, tabs: [mine])
        let work = SpaceState.Seed.mobile(68, tabs: [theirs])
        let (model, ask) = asking(in: home, others: [work])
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
        XCTAssertEqual(model.browser.shownTab?.id, mine.id, "Asking leaves the page as it is.")

        XCTAssertTrue(model.openLink(try XCTUnwrap(URL(string: "https://report.example/")), from: nil, of: run))
        XCTAssertEqual(model.browser.shownSpace?.id, work.id)
        let opened = try XCTUnwrap(model.browser.shownTab)
        XCTAssertEqual(opened.url, "https://report.example/")
        XCTAssertEqual(model.stage, .web(opened.id))
        XCTAssertEqual(model.pageRunID, run, "✦ on the page leads back to the run.")
        XCTAssertEqual(model.browser.spaceModel(home.id)?.tabs.models.map(\.id), [mine.id])
    }

    func testSettlingTheOpenChatReturnsToAgentsAndUndoRestoresIt() throws {
        let home = SpaceState.Seed.mobile(68)
        let (model, ask) = asking(in: home)
        let pinned = ask.startThread(in: home.id)
        ask.togglePin(pinned.id)
        model.open(run: pinned.id)
        model.perform(.settle, on: try XCTUnwrap(model.shownChat))
        XCTAssertEqual(model.stage, .agents)
        try XCTUnwrap(model.pages.notices.shown?.action).perform()
        XCTAssertEqual(model.stage, .chat(pinned.id))
        XCTAssertEqual(model.shownChat?.isPinned, true)
        XCTAssertNil(model.pages.notices.shown)

        model.perform(.settle, on: try XCTUnwrap(model.shownChat))
        XCTAssertNotNil(model.pages.notices.shown?.action)
        let blank = ask.startThread(in: home.id)
        model.open(run: blank.id)
        model.perform(.settle, on: blank)
        XCTAssertNil(ask.threadMetadata(blank.id))
        XCTAssertEqual(model.stage, .agents)
        XCTAssertNil(model.pages.notices.shown)
    }

    func testEachSpaceAndRunKeepsItsOwnDraft() async throws {
        let (home, work) = (SpaceState.Seed.mobile(69), SpaceState.Seed.mobile(70, locked: true))
        let (model, ask) = asking(in: home, others: [work])
        let chat = ask.startThread(in: home.id)
        model.followSelection()
        model.compose(to: nil)
        model.askDraft = "budget"
        model.compose(to: chat.id)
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
    }

    func testBackPastATabsFirstPageClosesItAndShowsTheTabItCameFrom() async throws {
        let model = MobileBrowserRootModel.fixture(.mobile(72))
        model.prepareBrowser()
        let origin = try XCTUnwrap(model.browser.shownTab?.id)
        XCTAssertTrue(model.pages.openFromAsk(try XCTUnwrap(URL(string: "https://child.ohm.test/"))))
        model.go(.page)
        let child = try XCTUnwrap(model.browser.shownTab?.id)
        XCTAssertTrue(model.canStepBack)
        model.stepBack()
        try await waitUntil("the tab to close") { model.browser.shownTab?.id == origin }
        XCTAssertFalse(model.browser.openTabIDs.contains(child))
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
        let space = SpaceState.Seed.mobile(52, locked: true)
        let model = MobileBrowserRootModel.fixture(space)
        let access = model.spaceAccess
        let unlocked = await access.unlock(try XCTUnwrap(model.browser.spaceModel(space.id)))
        XCTAssertTrue(unlocked)
        model.prepareBrowser()
        let page = try XCTUnwrap(model.selectedPage)
        let session = model.browser.sessionSeed
        let window = MobileBrowserCommandContext(
            model: model, transientBrowsing: BrowserTransientBrowsingCoordinator(),
            layoutDirection: .leftToRight, toggleSidebar: {}, togglePrivateBrowsing: {}, openInPrivateBrowsing: nil)
        let find = try XCTUnwrap(MobileBrowserCommand.all[.findInPage])
        XCTAssertTrue(find.isEnabled(window))

        access.lock(space.id)
        find.run(window)

        XCTAssertTrue(model.pages.activePage === page)
        XCTAssertNil(model.selectedPage)
        XCTAssertFalse(find.isEnabled(window))
        XCTAssertFalse(page.find.isPresented)
        XCTAssertEqual(model.browser.sessionSeed, session)

        let unlockedAgain = await access.unlock(try XCTUnwrap(model.browser.spaceModel(space.id)))
        XCTAssertTrue(unlockedAgain)
        XCTAssertTrue(model.selectedPage === page)
    }

    func testLockingTakesAwayAPageShownBeforeTheWindowWasReady() async throws {
        let space = SpaceState.Seed.mobile(57, locked: true)
        let model = MobileBrowserRootModel.fixture(space)
        let access = model.spaceAccess
        let unlocked = await access.unlock(try XCTUnwrap(model.browser.spaceModel(space.id)))
        XCTAssertTrue(unlocked)
        // A link that opens the app shows its page before the window prepares.
        model.pages.select()
        XCTAssertNotNil(model.pages.activePage)
        XCTAssertFalse(model.hasPreparedBrowser)

        access.lock(space.id)
        model.selectionChanged()

        XCTAssertNil(model.pages.activePage)
    }

    func testSettingsNameNoSiteALockedSpacePaused() async throws {
        let open = SpaceState.Seed.mobile(53)
        let locked = SpaceState.Seed.mobile(54, locked: true)
        let model = MobileBrowserRootModel.fixture(open, others: [locked])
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
        let mine = TabState.Seed(title: "Tides", url: URL(string: "https://tides.example/today"), placement: .current)
        let theirs = TabState.Seed(
            title: "Tides", url: URL(string: "https://tides.example/elsewhere"), placement: .current)
        let space = SpaceState.Seed.mobile(55, locked: true, tabs: [mine])
        let model = MobileBrowserRootModel.fixture(space, others: [.mobile(56, tabs: [theirs])])
        let access = model.spaceAccess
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
        let model = MobileBrowserRootModel.fixture(.mobile(71))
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
        try model.browser.core.send(SetSearchProviderEnabled(provider: .youTube, isEnabled: false))
        XCTAssertTrue(rows().isEmpty)
        field.openTyped(opening: .here)
        XCTAssertEqual(model.presentation.search?.isSubmitted, false)
        try model.browser.core.send(SetSearchProviderEnabled(provider: .youTube, isEnabled: true))
        field.leaveSite()

        // The core ranks what follows the notation, which is less than the field holds.
        model.send(.typedSearch("$yt cats"))
        try XCTUnwrap(rows().first { $0.title == "Search YouTube for “cats”" }).action(.here)
        XCTAssertNil(model.presentation.search)
        XCTAssertEqual(
            model.pages.activePage?.live.displayURL?.absoluteString,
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
        for modifier in [EventModifiers.shift, .option, .command, .control] {
            XCTAssertFalse(accept(.rightArrow, modifier, end, text, true, .leftToRight))
        }
        XCTAssertFalse(accept(.rightArrow, [], end, text, true, .rightToLeft))

        let composed = "cafe\u{0301}"
        let lastChar = composed.index(before: composed.endIndex)
        XCTAssertTrue(
            accept(.rightArrow, [], TextSelection(insertionPoint: composed.endIndex), composed, true, .leftToRight))
        XCTAssertFalse(accept(.rightArrow, [], TextSelection(insertionPoint: lastChar), composed, true, .leftToRight))
    }

    /// Where a new chat runs is the Space's, so what one window chose holds in another that never heard of it.
    func testANewChatStaysOnTheDeviceChosenInAnyWindow() {
        let space = SpaceState.Seed.mobile(91)
        let (model, ask, mac) = makeLinked(in: space, local: CapturingAskBackend())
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
    }

    /// The Mac with the least to do changes while a person writes, and what they wrote goes where the field said it would.
    func testAMessageBeingWrittenStaysOnItsMac() {
        let space = SpaceState.Seed.mobile(95)
        let (model, ask, first) = makeLinked(in: space)
        let second = link(to: ask)
        func setLoad(_ ratio: Double, of mac: UUID) {
            ask.macModels[mac, default: .init()].snapshot = RemoteProviderSettingsSnapshot()
                .with(hostLoad: DeviceHostLoad(loadRatio: ratio))
        }
        setLoad(0.1, of: first)
        setLoad(0.5, of: second)
        model.compose(to: nil)
        XCTAssertEqual(model.askMac?.id, first)
        model.askDraft = "Fix the build"
        setLoad(0.9, of: first)
        XCTAssertEqual(model.askMac?.id, first)
        XCTAssertEqual(model.askFolder.hostID, first)
        XCTAssertNil(ask.composers[space.id]?.destination.folder, "Nobody chose where it goes.")
        model.askDraft = ""
        XCTAssertEqual(model.askMac?.id, second)
    }

    /// A Mac linked meanwhile takes nothing that was written for this device, or for a model of it.
    func testAMessageBeingWrittenStaysOnThisDevice() async {
        let space = SpaceState.Seed.mobile(97)
        let (model, ask, old) = makeLinked(in: space, local: CapturingAskBackend())
        await ask.refreshProviders()
        ask.deviceLink.bridge.detach(old)
        let writes: [() -> Void] = [
            { model.askDraft = "Fix the build" },
            { model.chooseModel(providerID: "test", modelID: "default", effortID: nil) },
        ]
        for write in writes {
            ask.composers[space.id] = nil
            model.compose(to: nil)
            write()
            let mac = link(to: ask)
            XCTAssertNil(model.askMac)
            XCTAssertNil(model.askFolder.hostID)
            XCTAssertTrue(model.askTargetIsReachable)
            ask.composers[space.id] = nil
            XCTAssertEqual(model.askMac?.id, mac, "Nothing holds the next one.")
            ask.deviceLink.bridge.detach(mac)
        }
    }

    /// A folder on another Mac is offered once that Mac says what agents may do there, and turning it down leaves the
    /// message with the Mac it was written for, even one that is gone.
    func testTurningDownAFolderKeepsTheMacTheMessageWasFor() throws {
        let space = SpaceState.Seed.mobile(99)
        let (model, ask, first) = makeLinked(in: space, local: CapturingAskBackend())
        model.compose(to: nil)
        model.askDraft = "Water the garden"
        ask.deviceLink.bridge.detach(first)
        let second = link(to: ask)
        ask.threads = [
            BrowserAskThread(
                id: UUID(), title: "A", hostDeviceID: second, remoteSessionID: UUID(), workspacePath: "/work/garden",
                turns: [BrowserAskTurn(id: UUID(), prompt: "Hi", reply: "Hello", state: .done)], spaceID: space.id)
        ]
        XCTAssertNil(model.folderSuggestion)
        XCTAssertEqual(model.suggestedMac, second)
        ask.macModels[second, default: .init()].snapshot = RemoteProviderSettingsSnapshot()
            .with(AskPermissions(dial: .handsFree, editsFiles: true))
        XCTAssertEqual(model.folderSuggestion?.folder.hostID, second)

        model.dismissFolderSuggestion()
        XCTAssertNil(model.folderSuggestion)
        XCTAssertEqual(model.askFolder, AskFolder(hostID: first))
        XCTAssertFalse(model.askTargetIsReachable)
    }

    func testWordsNothingCouldAnswerGoToTheFirstMacLinked() {
        let space = SpaceState.Seed.mobile(98)
        let (model, ask, old) = makeLinked(in: space)
        ask.deviceLink.bridge.detach(old)
        model.compose(to: nil)
        model.askDraft = "Fix the build"
        let mac = link(to: ask)
        XCTAssertEqual(model.askMac?.id, mac)
    }

    func testAScratchPadGoesOnlyWhereItWasDrawn() throws {
        let (home, away) = (SpaceState.Seed.mobile(92), SpaceState.Seed.mobile(93))
        let (model, ask, mac) = makeLinked(in: home, others: [away])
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
    }

    func testAFirstMessageThatForksIsRefusedAndKept() {
        let (model, ask, _) = makeLinked(in: .mobile(94))
        model.compose(to: nil)
        model.askDraft = "/fork Try again"
        XCTAssertTrue(model.canSendPrompt)
        model.sendPrompt()
        XCTAssertTrue(ask.threads.isEmpty)
        XCTAssertEqual(model.askDraft, "/fork Try again")
        XCTAssertNotNil(model.pages.notices.shown)
    }

    // MARK: - Fixtures

    private func asking(
        in space: SpaceState.Seed, others: [SpaceState.Seed] = [], local: (any BrowserAskBackend)? = nil
    ) -> (MobileBrowserRootModel, AskSessionStore) {
        let model = MobileBrowserRootModel.fixture(space, others: others)
        let host = OhmIntelligenceHost { OhmIntelligence(local: { _, _ in local }, hosting: { _, _ in nil }) }
        let ask = host.activate().ask
        addTeardownBlock { await host.shutdown() }
        ask.threads = []
        ask.isSpaceLocked = { [weak model] id in
            guard let model, let space = model.browser.spaceModel(id) else { return false }
            return model.spaceAccess.isLocked(space)
        }
        model.ohm = host
        model.prepareBrowser()
        model.sceneDidChange(to: .active)
        return (model, ask)
    }

    private func makeLinked(
        in space: SpaceState.Seed, others: [SpaceState.Seed] = [], local: (any BrowserAskBackend)? = nil
    ) -> (MobileBrowserRootModel, AskSessionStore, UUID) {
        let (model, ask) = asking(in: space, others: others, local: local)
        for id in ask.composers.keys { ask.composers[id] = nil }
        for old in ask.deviceLink.pairedMacs { ask.deviceLink.bridge.detach(old.id) }
        return (model, ask, link(to: ask))
    }

    private func link(to ask: AskSessionStore) -> UUID {
        let bridge = ask.deviceLink.bridge
        let mac = DeviceIdentity(name: "Mac", kind: .macDesktop)
        XCTAssertTrue(
            bridge.remember(
                LinkedDevice(
                    id: mac.deviceID, name: mac.name, kind: mac.kind, publicKeyFingerprint: mac.fingerprint,
                    publicKeyData: mac.publicKeyData, grantedScope: .approve)))
        addTeardownBlock { @MainActor in bridge.detach(mac.deviceID) }
        return mac.deviceID
    }
}
