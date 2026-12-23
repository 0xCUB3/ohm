import UserNotifications
import XCTest

@testable import OhmMobile

/// What an agent's notification says when it is worded away from Ohm, from what the Macs last wrote.
final class AgentNoticeTests: XCTestCase {
    private var told: Set<String> = []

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
        XCTAssertEqual(notice(for: [run("", .finished)]).title, String(localized: "Ask"))
        var watched = run("Watched", .finished)
        watched.isWatched = true
        XCTAssertNil(AgentNotice.run(of: notice(for: [watched])))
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
