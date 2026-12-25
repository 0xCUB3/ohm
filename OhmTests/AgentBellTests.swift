import XCTest

@testable import Ohm

/// The rule both the Mac's notifications and the ones on a linked iPhone or iPad follow.
final class AgentBellTests: XCTestCase {
    private let chat = UUID()
    private var bell = AgentBell()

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
    }

    func testOnlyAPlainQuestionIsAnsweredFromOutsideTheChat() {
        let question = { (kind: BrowserAskApproval.Kind, verb: String?) in
            BrowserAskApproval(id: UUID(), summary: "", site: "", toolName: "act", kind: kind, actionVerb: verb)
        }
        XCTAssertTrue(question(.action, nil).takesYesOrNo)
        XCTAssertFalse(question(.action, "Pay").takesYesOrNo)
        XCTAssertFalse(question(.workspaceMissing, nil).takesYesOrNo)
    }

    private func rings(
        _ state: AgentRun.State, _ turn: UUID, question: UUID? = nil, isWatched: Bool = false
    ) -> Bool {
        !bell.rings(for: [
            AgentRun(
                id: chat, turnID: turn, state: state, startedAt: .now, changedAt: .now,
                question: question.map { .init(id: $0, summary: "", takesYesOrNo: true) }, isWatched: isWatched)
        ]).isEmpty
    }
}
