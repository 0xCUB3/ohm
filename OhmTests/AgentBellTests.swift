import XCTest

@testable import Ohm

/// The rule both the Mac's notifications and the ones on a linked iPhone or iPad follow.
final class AgentBellTests: XCTestCase {
    private let chat = UUID()
    private var bell = AgentBell()

    @MainActor
    func testLivePageCanOnlyCompleteItsOwnSignIn() {
        let tab = UUID()
        let other = UUID()
        let signIn = "browser_wait_for_sign_in"
        let unrelated = BrowserAskApproval(id: UUID(), summary: "", site: "", toolName: signIn, tabID: other)
        let unbound = BrowserAskApproval(id: UUID(), summary: "", site: "", toolName: signIn)
        let action = BrowserAskApproval(id: UUID(), summary: "", site: "", toolName: "act", tabID: tab)
        let matching = BrowserAskApproval(id: UUID(), summary: "", site: "", toolName: signIn, tabID: tab)
        let pending = [unrelated, unbound, action, matching]
        func completion(_ id: UUID?) -> UUID? {
            OhmTakeoverHost.signInApprovalID(in: pending, boundID: id, tabID: tab)
        }
        XCTAssertEqual(completion(nil), matching.id)
        XCTAssertEqual(completion(unbound.id), unbound.id)
        XCTAssertEqual(completion(matching.id), matching.id)
        XCTAssertNil(completion(action.id))
        XCTAssertNil(completion(unrelated.id))
        XCTAssertNil(completion(UUID()))
        XCTAssertNil(OhmTakeoverHost.signInApprovalID(in: [unbound, unrelated], boundID: nil, tabID: tab))
    }

    @MainActor
    func testLeavingNotificationWindowSelectionCancelsOnlyItsOwnRequest() {
        let intelligence = OhmIntelligence(local: { _, _ in nil }, hosting: { _, _ in nil })
        let ask = intelligence.ask
        let window = UUID()
        let latest = AgentNotificationDestination(hostDeviceID: UUID(), sessionID: chat)
        ask.notificationWindowID = window
        ask.notificationDestination = latest
        ask.clearNotificationDestination(in: UUID())
        ask.clearNotificationDestination(in: window, matching: .init(hostDeviceID: UUID(), sessionID: chat))
        XCTAssertEqual(ask.notificationDestination, latest)
        ask.clearNotificationDestination(in: window)
        XCTAssertNil(ask.notificationDestination)
        XCTAssertNil(ask.notificationWindowID)
    }

    @MainActor
    func testNoticeExtensionReceivesInitialAndChangedAISetting() throws {
        let appName = UUID().uuidString
        let app = try XCTUnwrap(UserDefaults(suiteName: appName))
        defer { app.removePersistentDomain(forName: appName) }
        let key = OhmAIFeatures.storageKey
        app.set(false, forKey: key)
        var synced: [Bool] = []
        let features = OhmAIFeatures(defaults: app, onSyncNoticePreference: { synced.append($0) })
        XCTAssertEqual(synced, [false])
        features.setEnabled(true)
        XCTAssertEqual(synced, [false, true])
        features.isEnabled = false
        XCTAssertEqual(synced, [false, true, false])
        XCTAssertFalse(app.bool(forKey: key))
    }

    func testRoutingHonorsVisibilityAndFallsBackAcrossDevices() {
        typealias Device = AgentNotificationRouter.Device
        let host = Device(
            id: UUID(), isMac: true, awake: true, unlocked: true, foreground: false, idleAge: 1, viewed: [])
        let client = Device(
            id: UUID(), isMac: true, awake: true, unlocked: true, foreground: true, idleAge: 9, viewed: [])
        let phone = Device(
            id: UUID(), isMac: false, awake: true, unlocked: true, foreground: true, idleAge: 0, viewed: [UUID()])
        let locked = Device(
            id: UUID(), isMac: true, awake: true, unlocked: false, foreground: true, idleAge: 0, viewed: [chat])
        let idle = Device(
            id: UUID(), isMac: true, awake: true, unlocked: true, foreground: true, idleAge: 300, viewed: [])
        let asleep = Device(
            id: UUID(), isMac: true, awake: false, unlocked: true, foreground: true, idleAge: 0, viewed: [chat])
        let reader = Device(
            id: UUID(), isMac: false, awake: true, unlocked: true, foreground: true, idleAge: 0, viewed: [chat, UUID()])
        func route(_ devices: [Device]) -> AgentNotificationRouter.Route {
            AgentNotificationRouter.route(session: chat, devices: devices)
        }
        XCTAssertEqual(route([reader, host, client]), .suppress)
        XCTAssertEqual(route([host, client, phone]), .device(client.id))
        XCTAssertEqual(route([phone, host, idle]), .device(host.id))
        XCTAssertEqual(route([locked, idle, asleep, phone]), .device(phone.id))
        XCTAssertEqual(route([locked, idle, asleep]), .cloud)
    }

    @MainActor
    func testTwoChatSurfacesKeepIndependentViewsAndResolveOnlyTheirHost() {
        let intelligence = OhmIntelligence(local: { _, _ in nil }, hosting: { _, _ in nil })
        let ask = intelligence.ask
        ask.isSpaceLocked = { _ in false }
        let host = UUID()
        let first = BrowserAskThread(id: UUID(), title: "", hostDeviceID: host, remoteSessionID: chat)
        let second = BrowserAskThread(id: UUID(), title: "", hostDeviceID: host, remoteSessionID: UUID())
        let a = UUID()
        ask.threads = [first, second]
        ask.setViewedThread(first.id, forSurface: a)
        ask.setViewedThread(second.id, forSurface: UUID())
        XCTAssertEqual(ask.viewedSessions(on: host).count, 2)
        ask.setViewedThread(nil, forSurface: a)
        XCTAssertEqual(ask.viewedSessions(on: host), Set([second.remoteSessionID].compactMap(\.self)))
        ask.isPersonHere = false
        XCTAssertTrue(ask.viewedSessions(on: host).isEmpty)
        ask.setViewedThreads([first.id], onDevice: host, until: .distantPast)
        XCTAssertFalse(ask.isViewedOnScreen(first.id))
        ask.setViewedThreads([first.id], onDevice: host)
        XCTAssertTrue(ask.isViewedOnScreen(first.id))
        ask.setViewedThreads([], onDevice: host)
        XCTAssertFalse(ask.isViewedOnScreen(first.id))
        var target = AgentNotificationDestination(hostDeviceID: host, sessionID: UUID(), parentSessionID: chat)
        XCTAssertEqual(ask.chat(for: target)?.id, first.id)
        XCTAssertNil(ask.chat(for: target, allowingParent: false))
        target.hostDeviceID = UUID()
        XCTAssertNil(ask.chat(for: target))
    }

    @MainActor
    func testNotificationPlacementRemembersFullTabVsSidebarPerChatAndFallsBackToLastUsed() {
        let intelligence = OhmIntelligence(local: { _, _ in nil }, hosting: { _, _ in nil })
        let ask = intelligence.ask
        let tabChat = BrowserAskThread(id: UUID(), title: "Full Tab")
        let sidebarChat = BrowserAskThread(id: UUID(), title: "Sidebar")
        let unseenChat = BrowserAskThread(id: UUID(), title: "From iPhone")
        ask.threads = [tabChat, sidebarChat, unseenChat]

        let tabSurface = UUID()
        let sidebarSurface = UUID()
        XCTAssertNil(ask.preferredPlacement(for: tabChat.id))

        ask.setViewedThread(tabChat.id, forSurface: tabSurface, in: .tab)
        XCTAssertEqual(ask.preferredPlacement(for: tabChat.id), .tab)
        XCTAssertEqual(ask.preferredPlacement(for: unseenChat.id), .tab)

        ask.setViewedThread(sidebarChat.id, forSurface: sidebarSurface, in: .sidebar)
        XCTAssertEqual(ask.preferredPlacement(for: sidebarChat.id), .sidebar)
        XCTAssertEqual(ask.preferredPlacement(for: tabChat.id), .tab)
        XCTAssertEqual(ask.preferredPlacement(for: unseenChat.id), .sidebar)

        ask.setViewedThread(sidebarChat.id, forSurface: tabSurface, in: .tab)
        XCTAssertEqual(ask.preferredPlacement(for: sidebarChat.id), .tab)

        ask.deleteThread(tabChat.id)
        ask.setViewedThread(sidebarChat.id, forSurface: sidebarSurface, in: .sidebar)
        XCTAssertEqual(ask.preferredPlacement(for: tabChat.id), .sidebar)
    }

    @MainActor
    func testReadingOnTheHostOrAPeerRetiresTheCallAfterTheReaderLeaves() throws {
        let intelligence = OhmIntelligence(local: { _, _ in nil }, hosting: { _, _ in nil })
        let ask = intelligence.ask
        let turn = BrowserAskTurn(id: UUID(), prompt: "Go", reply: "Done", state: .done, finishedAt: .now)
        ask.threads = [BrowserAskThread(id: chat, title: "", turns: [turn], hasUnread: true)]
        func report() throws -> AgentRun {
            try XCTUnwrap(AgentRun(try XCTUnwrap(ask.threadMetadata(chat)), in: ask, isHidden: false))
        }

        let surface = UUID()
        ask.isPersonHere = false
        ask.setViewedThread(chat, forSurface: surface)
        XCTAssertTrue(try report().calls)
        ask.isPersonHere = true
        ask.setViewedThread(nil, forSurface: surface)
        XCTAssertFalse(try report().calls)

        ask.markUnread(chat)
        XCTAssertTrue(try report().calls)
        let peer = UUID()
        ask.setViewedThreads([chat], onDevice: peer)
        ask.setViewedThreads([], onDevice: peer)
        XCTAssertFalse(try report().calls)
    }

    func testAQuestionAndAnOutcomeEachRingOnce() {
        let (turn, first, second) = (UUID(), UUID(), UUID())
        XCTAssertFalse(rings(.running, turn))
        XCTAssertTrue(rings(.needsYou, turn, question: first))
        XCTAssertFalse(rings(.needsYou, turn, question: first))
        XCTAssertFalse(rings(.running, turn))
        XCTAssertTrue(rings(.needsYou, turn, question: second))
        XCTAssertTrue(rings(.finished, turn))
        XCTAssertFalse(rings(.finished, turn))
    }

    func testOnlyAReportingOrUnlinkedMacCanRetireItsRunningTurn() {
        let first = UUID()
        let other = UUID()
        let running = AgentRun(
            id: chat, turnID: UUID(), macID: first, state: .running, startedAt: .now, changedAt: .now)
        var finished = running
        finished.state = .finished
        XCTAssertTrue(bell.rings(for: [running], reporting: [first]).isEmpty)
        XCTAssertTrue(bell.rings(for: [], reporting: [other], linked: [first, other]).isEmpty)
        XCTAssertEqual(bell.rings(for: [finished], reporting: [first]), [finished])

        XCTAssertTrue(bell.rings(for: [running], reporting: [first]).isEmpty)
        XCTAssertTrue(bell.rings(for: [], reporting: [first]).isEmpty)
        XCTAssertTrue(bell.rings(for: [finished], reporting: [first]).isEmpty)

        XCTAssertTrue(bell.rings(for: [running], reporting: [first]).isEmpty)
        XCTAssertTrue(bell.rings(for: [], reporting: [other], linked: [other]).isEmpty)
        XCTAssertTrue(bell.rings(for: [finished], reporting: [first]).isEmpty)
    }

    func testPrivateInputCallsOnceWithoutAnApprovalID() {
        let turn = UUID()
        XCTAssertTrue(rings(.needsYou, turn))
        XCTAssertFalse(rings(.needsYou, turn))
    }

    func testWhatIsWatchedRingsOnlyOnceThePersonLooksAway() {
        let (turn, question) = (UUID(), UUID())
        XCTAssertFalse(rings(.needsYou, turn, question: question, isWatched: true))
        XCTAssertTrue(rings(.needsYou, turn, question: question))
        XCTAssertFalse(rings(.needsYou, turn, question: question, isWatched: true))
        XCTAssertFalse(rings(.needsYou, turn, question: question))
    }

    func testAChatSeenOrMarkedUnreadStaysQuiet() {
        let turn = UUID()
        XCTAssertFalse(rings(.finished, turn), "Marked unread by hand")
        XCTAssertFalse(rings(.running, UUID()))
        XCTAssertTrue(bell.rings(for: []).isEmpty, "Seen as it ended")
        XCTAssertFalse(rings(.failed, turn), "Marked unread later")
        let next = UUID()
        XCTAssertFalse(rings(.running, next))
        XCTAssertFalse(rings(.finished, next, isSeen: true))
        XCTAssertFalse(rings(.finished, next), "Marked unread after it was seen")
    }

    func testOnlyAPlainQuestionIsAnsweredFromOutsideTheChat() {
        let question = { (kind: BrowserAskApproval.Kind, verb: String?) in
            BrowserAskApproval(id: UUID(), summary: "", site: "", toolName: "act", kind: kind, actionVerb: verb)
        }
        XCTAssertTrue(question(.action, nil).takesYesOrNo)
        XCTAssertFalse(question(.action, "Pay").takesYesOrNo)
        XCTAssertFalse(question(.workspaceMissing, nil).takesYesOrNo)
        let check = BrowserAskApproval(
            id: UUID(), summary: "", site: "", toolName: "browser_human_check", signInNeed: .check)
        XCTAssertFalse(check.takesYesOrNo, "Only the page can be told that a person is there.")
    }

    private func rings(
        _ state: AgentRun.State, _ turn: UUID, question: UUID? = nil, isWatched: Bool = false, isSeen: Bool? = nil
    ) -> Bool {
        !bell.rings(for: [
            AgentRun(
                id: chat, turnID: turn, state: state, startedAt: .now, changedAt: .now,
                question: question.map { .init(id: $0, summary: "", takesYesOrNo: true) }, isWatched: isWatched,
                isSeen: isSeen)
        ]).isEmpty
    }
}
