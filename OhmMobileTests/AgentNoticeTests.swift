import UserNotifications
import XCTest

@testable import OhmMobile

/// What an agent's notification says when it is worded away from Ohm, from what the Macs last wrote.
final class AgentNoticeTests: XCTestCase {
    private var told: Set<String> = []

    func testCloudBellOnlyOpensTheCallItsHostRouted() throws {
        var alert = run("Routed", .finished, at: 1)
        alert.macID = UUID()
        alert.routedCallIDs = [alert.callID]
        var silent = run("Silent", .needsYou, at: 2)
        silent.routedCallIDs = []
        let legacy = run("Older Mac", .finished, at: 3)
        let content = notice(for: [alert, silent, legacy])
        XCTAssertEqual(AgentNotice.destination(of: content), alert.destination)
        XCTAssertNil(AgentNotice.destination(of: notice(for: [alert, silent, legacy])))
        let failure = UNMutableNotificationContent()
        failure.userInfo[AgentNotificationDestination.key] = alert.destination.encoded
        XCTAssertNil(AgentNotice.run(of: failure))
        XCTAssertEqual(AgentNotice.destination(of: failure), alert.destination)
    }

    func testRunsThatRangTogetherAreEachToldOnce() {
        let runs = [run("First", .finished, at: 1), run("Second", .needsYou, at: 2), run("Third", .running, at: 3)]
        XCTAssertEqual(notice(for: runs).title, "Second")
        XCTAssertEqual(notice(for: runs).title, "First")
        let spare = notice(for: runs)
        XCTAssertNil(spare.sound)
        XCTAssertNil(AgentNotice.run(of: spare))
    }

    func testOnlyAPlainQuestionHasAnswersOnIt() {
        XCTAssertEqual(
            notice(for: [run("Submit", .needsYou, takesYesOrNo: true)]).categoryIdentifier,
            AgentNotice.questionCategory)
        XCTAssertEqual(notice(for: [run("Pay", .needsYou, takesYesOrNo: false)]).categoryIdentifier, "")
        XCTAssertTrue(
            AgentNotice.categories.flatMap(\.actions).allSatisfy {
                $0.options.contains(.authenticationRequired)
            })
    }

    func testAChatThatTakesUnlockingOrIsWatchedGivesNothingAway() {
        XCTAssertEqual(notice(for: [run("", .finished)]).title, String(localized: "Agents"))
        var watched = run("Watched", .finished)
        watched.isWatched = true
        XCTAssertNil(AgentNotice.run(of: notice(for: [watched])))
    }

    func testLiveReadClearsOnlyTheReportingMacAndKeepsOtherCallsInTheBadge() throws {
        var first = run("Read", .finished)
        first.macID = UUID()
        var other = first
        other.macID = UUID()
        var pending = run("Answer", .needsYou)
        pending.macID = first.macID
        let shown = try [delivered(first), delivered(other)]
        let stale = AgentRunReport(macID: first.macID, runs: [first], writtenAt: .now)
        first.isSeen = true
        let live = AgentRunReport(macID: first.macID, runs: [first, pending], writtenAt: nil)
        let cached = AgentRunReport(macID: other.macID, runs: [], writtenAt: .distantPast)
        let news = MobileAgentRuns.News(reports: [live, cached], macs: [first.macID, other.macID], cloud: [stale])
        let update = AgentNotice.update(shown, from: news.noticeReports, macs: news.macs)
        XCTAssertEqual(update.removed, [first.deliveryID])
        XCTAssertEqual(update.badge, 2)
    }

    func testCloudReadBeforePairingsLoadAndFallbackAfterAllHostsReport() throws {
        var first = run("Watched", .needsYou)
        first.macID = UUID()
        var other = run("Unreachable", .finished)
        other.macID = UUID()
        let fallback = AgentNotice.failurePrefix + "unknown"
        let shown = try [
            delivered(first.redacted), delivered(other),
            XCTUnwrap(AgentNotice(.init(identifier: fallback, content: UNMutableNotificationContent(), trigger: nil))),
        ]
        first.isWatched = true
        let cloud = [AgentRunReport(macID: first.macID, runs: [first], writtenAt: .now)]
        let news = MobileAgentRuns.News(reports: [], macs: nil, cloud: cloud)
        let partial = AgentNotice.update(shown, from: news.noticeReports)
        XCTAssertEqual(partial.removed, [first.deliveryID])
        XCTAssertEqual(partial.badge, 1)
        let settled = AgentRunReport(macID: other.macID, runs: [], writtenAt: .now)
        let complete = AgentNotice.update(shown, from: cloud + [settled])
        XCTAssertEqual(complete.removed, shown.map(\.identifier))
        XCTAssertEqual(complete.badge, 0)
    }

    func testDismissalUsesHostAndChatAcrossTurnsQuestionsAndDestinationOnlyFailures() throws {
        var question = run("Approve", .needsYou, takesYesOrNo: true)
        question.macID = UUID()
        question.parentSessionID = UUID()
        let later = AgentRun(
            id: question.id, turnID: UUID(), macID: question.macID, state: .finished, startedAt: .now, changedAt: .now)
        var other = later
        other.macID = UUID()
        let failure = UNMutableNotificationContent()
        failure.userInfo[AgentNotificationDestination.key] = question.destination.encoded
        let failed = try XCTUnwrap(AgentNotice(.init(identifier: "failure", content: failure, trigger: nil)))
        let shown = try [delivered(question), delivered(later), failed, delivered(other)]
        let update = AgentNotice.update(shown, dismissing: later, among: [question, other])
        XCTAssertEqual(update.removed, [question.deliveryID, later.deliveryID, failed.identifier])
        XCTAssertEqual(update.badge, 1)
        let quiet = AgentNotice.update(shown, from: [.init(macID: later.macID, runs: [], writtenAt: .now)])
        XCTAssertEqual(quiet.removed, update.removed)
        XCTAssertEqual(quiet.badge, 1)
    }

    func testLaggingLinkedChatsDoNotRestoreADismissedOrWatchedBadge() {
        let host = UUID()
        var dismissed = run("Dismissed", .finished)
        dismissed.macID = host
        var watched = run("Watched", .needsYou)
        watched.macID = host
        let newest = AgentRun(
            id: dismissed.id, turnID: UUID(), macID: host, state: .needsYou, startedAt: .now, changedAt: .now)
        let live = AgentRunReport(macID: host, runs: [dismissed, watched], writtenAt: nil)
        watched.isWatched = true
        let cloud = AgentRunReport(macID: host, runs: [watched], writtenAt: .now)
        func badge(_ report: AgentRunReport) -> Int {
            let news = MobileAgentRuns.News(
                reports: [report], macs: [host], cloud: [cloud], dismissed: [dismissed.deliveryID])
            return AgentNotice.update([], from: news.noticeReports).badge
        }
        XCTAssertEqual(badge(live), 0)
        XCTAssertEqual(badge(.init(macID: host, runs: [newest, watched], writtenAt: nil)), 1)
    }

    func testHidingContentRetiresOnlyTheExposedCopyOfAnActiveCall() throws {
        var call = run("Private", .finished)
        call.macID = UUID()
        var settings = AgentActivitySettings.standard
        settings.hideContent = true
        let shown = try [delivered(call), delivered(call.redacted, identifier: "hidden")]
        let update = AgentNotice.update(
            shown, from: [.init(macID: call.macID, runs: [call], writtenAt: .now)], settings: settings)
        XCTAssertEqual(update.removed, [call.deliveryID])
        XCTAssertEqual(update.badge, 1)
    }

    private func delivered(_ run: AgentRun, identifier: String? = nil) throws -> AgentNotice {
        let content = UNMutableNotificationContent()
        AgentNotice.fill(content, with: run, among: [run])
        return try XCTUnwrap(
            AgentNotice(.init(identifier: identifier ?? run.deliveryID, content: content, trigger: nil)))
    }

    private func notice(for runs: [AgentRun]) -> UNNotificationContent {
        let content = UNMutableNotificationContent()
        content.sound = .default
        told = AgentNotice.word(content, for: runs, told: told)
        return content
    }

    private func run(
        _ title: String, _ state: AgentRun.State, at time: TimeInterval = 0, takesYesOrNo: Bool? = nil
    ) -> AgentRun {
        AgentRun(
            id: UUID(), turnID: UUID(), state: state, title: title, startedAt: .now,
            changedAt: Date(timeIntervalSince1970: time),
            question: takesYesOrNo.map { .init(id: UUID(), summary: "", takesYesOrNo: $0) })
    }
}
