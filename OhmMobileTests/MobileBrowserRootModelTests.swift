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
        model.startNewChat()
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
