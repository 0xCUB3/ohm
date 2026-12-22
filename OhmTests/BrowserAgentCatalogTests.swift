import AppKit
import XCTest

@testable import Ohm

/// Tools share the core's live permission boundary and never expose private tabs.
@MainActor
final class BrowserAgentCatalogTests: XCTestCase {
    // MARK: - Types

    private struct Visit: Decodable {
        let title: String
        let url: String
        let lastVisitedAt: String
    }

    // MARK: - Actions - Catalogs

    func testPrivateCreationValidatesBeforeMutationAndNeverExposesPrivateTabs() async throws {
        let fixture = try BrowserAgentFixture()
        let before = fixture.application.stackedWindowIDs
        await fixture.assertRefused("open_private_window", ["url": .string("javascript:alert(1)")])
        XCTAssertEqual(fixture.application.stackedWindowIDs, before)
        let answer = try await fixture.invoke("open_private_window", ["url": .string("https://example.com/private")])
        defer { fixture.application.closePrivateBrowsingWindow() }
        XCTAssertNotNil(answer["windowID"])
        XCTAssertNil(answer["tabID"])
        XCTAssertNil(answer["spaceID"])
        let tab = try XCTUnwrap(fixture.application.privateBrowser.shownTab)
        XCTAssertEqual(tab.url, "https://example.com/private")
        // Private browsing the person already has open never takes an agent's address.
        let privateTabs = try XCTUnwrap(fixture.application.privateBrowser.shownSpace).tabs.models.count
        await fixture.assertRefused("open_private_window", ["url": .string("https://example.com/second")])
        _ = try await fixture.invoke("open_private_window")
        XCTAssertEqual(try XCTUnwrap(fixture.application.privateBrowser.shownSpace).tabs.models.count, privateTabs)
        let listed = try await fixture.invoke("list_tabs")
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(listed), as: UTF8.self).contains(tab.id.uuidString))
        await fixture.assertRefused("show_tab", ["tab": .string(tab.id.uuidString)])
        fixture.application.privateBrowser.seedVisit(
            to: try XCTUnwrap(URL(string: "https://example.com/private")), titled: "Private history coverage")
        XCTAssertTrue(
            try XCTUnwrap(fixture.application.privateBrowser.shownSpace).history.entries.contains {
                $0.url == "https://example.com/private"
            })
        let history = try await fixture.invoke("search_history", ["query": .string("example.com/private")])
        XCTAssertEqual(try history["entries"]?.decoded(as: [Visit].self).count, 0)
        try fixture.core.send(SetAgents(isOn: false))
        await fixture.assertRefused("open_private_window")
    }

    func testAWindowOpensOnlyOnceThePersonAgreesAndAgainWithoutAskingWhenTheyLetIt() async throws {
        let fixture = try BrowserAgentFixture()
        let before = fixture.application.stackedWindowIDs
        fixture.answers.windows = .declined
        await fixture.assertRefused("open_window", ["space": .string(fixture.space.id.uuidString)])
        await fixture.assertRefused("open_private_window")
        XCTAssertEqual(fixture.application.stackedWindowIDs, before)
        XCTAssertFalse(fixture.windows.isOpen(.private))
        XCTAssertEqual(fixture.answers.openings.map(\.kind), [.window, .privateWindow])
        XCTAssertEqual(fixture.answers.openings.first?.agentName, "Test")
        fixture.answers.windows = .whileConnected
        let first = try await fixture.invoke("open_blank_window", ["space": .string(fixture.space.id.uuidString)])
        let second = try await fixture.invoke("open_blank_window", ["space": .string(fixture.space.id.uuidString)])
        defer {
            for answer in [first, second] {
                if let id = answer["windowID"]?.string.flatMap(UUID.init(uuidString:)) {
                    fixture.windows.window(for: id)?.close()
                }
            }
        }
        XCTAssertEqual(fixture.answers.openings.count, 3)
        // A private window is asked about every time.
        fixture.answers.windows = .declined
        await fixture.assertRefused("open_private_window")
        XCTAssertEqual(fixture.answers.openings.last?.kind, .privateWindow)
        XCTAssertFalse(fixture.windows.isOpen(.private))
    }

    func testLockedSpacesRedactListingsAndDenyPublicWindowCreation() async throws {
        let fixture = try BrowserAgentFixture()
        fixture.application.browser.seedVisit(
            to: try XCTUnwrap(URL(string: "https://example.com/locked-history")), titled: "Locked history coverage")
        let visible = try await fixture.invoke("search_history", ["query": .string("Locked history coverage")])
        XCTAssertEqual(try visible["entries"]?.decoded(as: [Visit].self).count, 1)
        fixture.application.browser.updateSpaceAccessPolicy(.deviceOwnerAuthentication, in: fixture.space.id)
        let before = fixture.application.stackedWindowIDs
        let listing = try await fixture.invoke("list_spaces")
        let spaces = try XCTUnwrap(listing["spaces"]?.decoded(as: [AgentJSON].self))
        let locked = try XCTUnwrap(spaces.first { $0["id"]?.string == fixture.space.id.uuidString })
        XCTAssertEqual(locked["locked"], .bool(true))
        XCTAssertNil(locked["active"])
        XCTAssertNil(locked["symbol"])
        XCTAssertNil(locked["icon"])
        let history = try await fixture.invoke("search_history", ["query": .string("Locked history coverage")])
        XCTAssertEqual(try history["entries"]?.decoded(as: [Visit].self).count, 0)
        for name in ["open_window", "open_blank_window", "open_quick_window"] {
            var arguments: [String: AgentJSON] = ["space": .string(fixture.space.id.uuidString)]
            if name != "open_blank_window" { arguments["url"] = .string("https://example.com/locked") }
            await fixture.assertRefused(name, arguments)
        }
        XCTAssertEqual(fixture.application.stackedWindowIDs, before)
    }

    func testSearchHistoryReturnsSubSpaceGroupVisitOnce() async throws {
        let fixture = try BrowserAgentFixture()
        let beforeIDs = Set(fixture.application.browser.spaceModels.map(\.id))
        try fixture.application.browser.addSubSpace(after: fixture.space.id)
        let subSpace = try XCTUnwrap(fixture.application.browser.spaceModels.first { !beforeIDs.contains($0.id) })
        try fixture.core.send(AllowAgentSpace(spaceID: subSpace.id, allowed: true))

        let groupURL = try XCTUnwrap(URL(string: "https://example.com/subspace-group-visit"))
        fixture.application.browser.seedVisit(to: groupURL, titled: "Sub-Space Group Visit", in: subSpace.id)

        let result = try await fixture.invoke("search_history", ["query": .string("Sub-Space Group Visit")])
        let entries = try XCTUnwrap(result["entries"]?.decoded(as: [Visit].self))
        XCTAssertEqual(entries.map(\.url), [groupURL.absoluteString])
    }

    func testAskBridgeTargetsActiveNormalWindowAndRespectsExplicitPageAndLocks() async throws {
        let fixture = try BrowserAgentFixture()
        let app = fixture.application
        let bridge = OhmOhmBrowserBridge(application: app)
        let request = BrowserMacWindowRequest.normal(sourceWindowID: app.browser.windowID)
        let model = try XCTUnwrap(app.windowCoordinator.model(for: request))
        defer { app.windowCoordinator.closeWindow(request.id) }

        let space = fixture.space
        let firstTabID = try XCTUnwrap(
            model.browser.openNewTab(
                url: try XCTUnwrap(URL(string: "https://example.com/first")), in: space.id, selecting: true))
        let videoTabID = try XCTUnwrap(
            model.browser.openNewTab(
                url: try XCTUnwrap(URL(string: "https://video.example/watch?v=1")), in: space.id, selecting: true))
        app.browser.selectSpace(space.id)
        app.browser.selectTab(firstTabID)

        // Active tab follows the normal window model, not the headless application.browser store.
        let activeID = await bridge.activeTabID()
        XCTAssertEqual(activeID, videoTabID)
        let listed = await bridge.listTabs(includePrivate: false)
        XCTAssertTrue(listed.contains { $0.id == videoTabID && $0.isActive })
        XCTAssertFalse(listed.contains { $0.id == firstTabID && $0.isActive })

        // Focusing mutates the normal window model instead of only application.browser.
        let focused = await bridge.focusTab(id: firstTabID)
        XCTAssertTrue(focused)
        XCTAssertEqual(model.browser.selectedTabID(in: space.id), firstTabID)

        // Shared pinned tabs selected in a Sub-Space resolve as active and return metadata.
        let pinnedID = try XCTUnwrap(
            model.browser.openNewTab(
                url: try XCTUnwrap(URL(string: "https://video.example/pinned")), in: space.id, selecting: false))
        model.browser.selectSpace(space.id)
        model.browser.pinTab(pinnedID)
        XCTAssertEqual(space.tabs.model(pinnedID)?.placement, .pinned)
        let beforeIDs = Set(model.browser.spaceModels.map(\.id))
        try model.browser.addSubSpace(after: space.id)
        let subSpace = try XCTUnwrap(model.browser.spaceModels.first { !beforeIDs.contains($0.id) })
        model.browser.selectSpace(subSpace.id)
        model.browser.selectTab(pinnedID)
        let subActiveID = await bridge.activeTabID()
        XCTAssertEqual(subActiveID, pinnedID)
        let subMeta = bridge.tabMetadata(for: pinnedID, in: subSpace.id)
        XCTAssertEqual(subMeta.address, "https://video.example/pinned")
        XCTAssertEqual(bridge.pageToName(ofTab: pinnedID, in: subSpace.id).address, subMeta.address)

        // A page no chip shows, such as a local file, gives nothing away, its title included.
        let fileID = try XCTUnwrap(
            model.browser.openNewTab(
                url: URL(fileURLWithPath: "/tmp/Private Plans.html"), in: subSpace.id, selecting: false))
        let filePage = bridge.pageToName(ofTab: fileID, in: subSpace.id)
        XCTAssertNil(filePage.title)
        XCTAssertNil(filePage.address)

        // Locked Space suppresses activeTabID and tabMetadata.
        app.browser.updateSpaceAccessPolicy(.deviceOwnerAuthentication, in: subSpace.id)
        let lockedActiveID = await bridge.activeTabID()
        XCTAssertNil(lockedActiveID)
        let lockedMeta = bridge.tabMetadata(for: pinnedID, in: subSpace.id)
        XCTAssertNil(lockedMeta.title)
        XCTAssertNil(lockedMeta.address)
        app.browser.unlockForTesting(subSpace.value.seed)
        app.browser.updateSpaceAccessPolicy(.open, in: subSpace.id)

        // Explicit per-turn attached page overrides a stale thread boundTabID.
        let explicitLink = app.browser.core.linkToCopy(
            try XCTUnwrap(URL(string: "https://video.example/watch?v=1")), title: "Video")
        let explicitPage = BrowserAskPageContext(
            link: explicitLink, title: "Video", tabID: videoTabID, spaceID: space.id)
        let turnWithPage = BrowserAskTurnRequest(
            threadID: UUID(), turnID: UUID(), prompt: "reload", steer: false,
            providerID: nil, modelID: nil, effortID: nil, workspacePath: nil, clearWorkspace: false,
            fullAccess: false, hostDeviceID: nil, remoteSessionID: nil, page: explicitPage,
            boundTabID: firstTabID, spaceID: space.id)
        XCTAssertEqual(OhmMacAskBackend.targetTabID(for: turnWithPage), videoTabID)
        let turnWithoutPage = BrowserAskTurnRequest(
            threadID: UUID(), turnID: UUID(), prompt: "reload", steer: false,
            providerID: nil, modelID: nil, effortID: nil, workspacePath: nil, clearWorkspace: false,
            fullAccess: false, hostDeviceID: nil, remoteSessionID: nil, page: nil,
            boundTabID: firstTabID, spaceID: space.id)
        XCTAssertEqual(OhmMacAskBackend.targetTabID(for: turnWithoutPage), firstTabID)

        // A prompt without a page names no site, however the window looks, so no note for one goes with it.
        model.browser.selectSpace(space.id)
        model.browser.selectTab(videoTabID)
        let turnWithoutAnyPage = BrowserAskTurnRequest(
            threadID: UUID(), turnID: UUID(), prompt: "hello", steer: false,
            providerID: nil, modelID: nil, effortID: nil, workspacePath: nil, clearWorkspace: false,
            fullAccess: false, hostDeviceID: nil, remoteSessionID: nil, page: nil, spaceID: space.id)
        XCTAssertNil(OhmMacAskBackend.targetTabID(for: turnWithoutAnyPage))
        XCTAssertNil(bridge.memoryOrigin(for: turnWithoutAnyPage).access.origin)
        XCTAssertNotNil(bridge.memoryOrigin(for: turnWithPage).access.origin)
    }

    func testAChatsTabsAreItsOwnAndTakeNothingFromThePerson() async throws {
        let fixture = try BrowserAgentFixture()
        let app = fixture.application
        let request = BrowserMacWindowRequest.normal(sourceWindowID: app.browser.windowID)
        let model = try XCTUnwrap(app.windowCoordinator.model(for: request))
        defer { app.windowCoordinator.closeWindow(request.id) }
        let space = fixture.space
        let mine = try XCTUnwrap(
            model.browser.openNewTab(url: try XCTUnwrap(URL(string: "about:blank")), in: space.id, selecting: true))
        let order = space.sidebar.section(.current).rows.map(\.id)

        let chat = UUID()
        let bridge = OhmOhmBrowserBridge(application: app).hand(for: chat)
        let other = OhmOhmBrowserBridge(application: app).hand(for: UUID())
        bridge.homeSpaceID = space.id
        let page = try XCTUnwrap(URL(string: "about:blank"))
        let first = try XCTUnwrap(model.browser.openAgentTab(page, for: chat, in: space.id))
        let second = try XCTUnwrap(model.browser.openAgentTab(page, for: chat, in: space.id))

        XCTAssertEqual(model.browser.selectedTabID(in: space.id), mine)
        XCTAssertEqual(space.sidebar.section(.current).rows.map(\.id), order)
        let own = await bridge.listTabs(includePrivate: false).filter(\.isAgentTab).map(\.id)
        XCTAssertEqual(Set(own), [first, second])
        let seenByOther = await other.listTabs(includePrivate: false).map(\.id)
        XCTAssertFalse(seenByOther.contains(first), "Another chat's tabs are neither its own nor the person's")

        // The person looks at one and keeps the other: neither closes with the chat.
        model.browser.selectTab(first)
        let closedWhileShown = await bridge.closeTab(id: first)
        XCTAssertFalse(closedWhileShown)
        XCTAssertTrue(model.browser.keepAgentTab(second, in: space.id))
        let third = try XCTUnwrap(model.browser.openAgentTab(page, for: chat, in: space.id))
        XCTAssertTrue(model.browser.closeAgentTabs(of: chat, keepingShown: true))
        XCTAssertNil(space.tabs.model(third))
        XCTAssertEqual(space.tabs.model(first)?.placement, .current)
        XCTAssertEqual(space.tabs.model(second)?.placement, .current)
        XCTAssertEqual(model.browser.selectedTabID(in: space.id), first)
        let left = await bridge.listTabs(includePrivate: false).filter(\.isAgentTab)
        XCTAssertTrue(left.isEmpty)
    }
}
