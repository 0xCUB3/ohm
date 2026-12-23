import XCTest

@testable import Ohm

/// The rule both the Mac's notifications and the ones on a linked iPhone or iPad follow.
final class AgentBellTests: XCTestCase {
    private let chat = UUID()
    private var bell = AgentBell()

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
