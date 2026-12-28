import XCTest

@testable import OhmMobile

/// When the Live Activity stays, changes and goes. Ohm can't bring one back while it is off screen, so a card that goes
/// too soon is lost.
final class AgentRunLedgerTests: XCTestCase {
    private let mac = UUID()
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    func testOnlyWordFromItsOwnMacEndsARun() throws {
        let run = run(.running)
        var ledger = AgentRunLedger(card: card(run))
        let other = AgentRunReport(macID: UUID(), runs: [], writtenAt: nil)
        let older = AgentRunReport(macID: mac, runs: [], writtenAt: start.addingTimeInterval(-60))
        for reports in [[], [other], [older]] {
            ledger.take(reports, from: [mac], at: start.addingTimeInterval(60))
            XCTAssertEqual(shown(step(&ledger, card(run), after: 60))?.lead.state, .running)
        }
        ledger.take([], from: nil, at: start.addingTimeInterval(60))
        XCTAssertTrue(ledger.hasOpenRuns, "The linked Macs can't be read")
        ledger.take([report([], after: 70)], from: [mac], at: start.addingTimeInterval(70))
        XCTAssertEqual(step(&ledger, card(run), after: 70), .leave)
        XCTAssertEqual(step(&ledger, card(run), after: 79), .clear)
        XCTAssertNil(ledger.nextLook(after: start.addingTimeInterval(79)))
    }

    func testUnlinkingAMacEndsItsRuns() {
        let run = run(.running)
        var ledger = AgentRunLedger(card: card(run))
        ledger.take([], from: [], at: start)
        XCTAssertFalse(ledger.hasOpenRuns)
    }

    func testADroppedLinkIsOfflineOnlyOnceItLasts() {
        let run = run(.running)
        var lost = run
        lost.state = .unreachable
        var ledger = AgentRunLedger(card: card(run))
        ledger.take([report([lost], after: 10)], from: [mac], at: start.addingTimeInterval(10))
        XCTAssertEqual(shown(step(&ledger, card(run), after: 10))?.lead.state, .running)
        XCTAssertEqual(ledger.nextLook(after: start.addingTimeInterval(10)), start.addingTimeInterval(70))
        ledger.take([report([lost], after: 71)], from: [mac], at: start.addingTimeInterval(71))
        XCTAssertEqual(shown(step(&ledger, card(run), after: 71))?.lead.state, .unreachable)
        ledger.take([report([run], after: 80)], from: [mac], at: start.addingTimeInterval(80))
        XCTAssertNil(shown(step(&ledger, card(run), after: 80))?.lead.quietSince)
    }

    func testAnAgentThatGoesOnAfterItsTurnKeepsItsCard() throws {
        let run = run(.running)
        var ledger = AgentRunLedger(card: card(run))
        let done = ended(run, after: 10)
        ledger.take([report([done], after: 10)], from: [mac], at: start.addingTimeInterval(10))
        guard case .settle(let settling) = step(&ledger, card(run), after: 10) else { return XCTFail("Ended at once") }
        XCTAssertEqual(settling.lead.state, .finished)
        var waiting = run
        waiting.waitsSince = start.addingTimeInterval(10)
        ledger.take([report([waiting], after: 12)], from: [mac], at: start.addingTimeInterval(12))
        XCTAssertEqual(shown(step(&ledger, settling, after: 12))?.lead.isWaiting, true)
        XCTAssertNil(ledger.nextLook(after: start.addingTimeInterval(12)))
    }

    func testAnOutcomeStaysUntilItIsSeen() {
        let run = run(.running)
        var ledger = AgentRunLedger(card: card(run))
        let done = ended(run, after: 10)
        ledger.take([report([done], after: 10)], from: [mac], at: start.addingTimeInterval(10))
        _ = step(&ledger, card(run), after: 10)
        guard case .end(let last, let life) = step(&ledger, card(done), after: 19) else { return XCTFail("Didn't end") }
        XCTAssertEqual(life, AgentRun.outcomeLife)
        XCTAssertNil(ledger.nextLook(after: start.addingTimeInterval(19)), "Would look again without end")
        XCTAssertEqual(step(&ledger, last, isOver: true, after: 30), .leave)
        var seen = done
        seen.isSeen = true
        ledger.take([report([seen], after: 40)], from: [mac], at: start.addingTimeInterval(40))
        XCTAssertEqual(step(&ledger, last, isOver: true, after: 40), .clear)
    }

    func testAnEndSeenOnTheMacStillShowsHowItWent() {
        let run = run(.running)
        var ledger = AgentRunLedger(card: card(run))
        var seen = ended(run, after: 10)
        seen.isSeen = true
        ledger.take([report([seen], after: 10)], from: [mac], at: start.addingTimeInterval(10))
        guard case .settle(let settling) = step(&ledger, card(run), after: 10) else { return XCTFail("Went at once") }
        guard case .end(let last, let life) = step(&ledger, settling, after: 19) else { return XCTFail("Didn't end") }
        XCTAssertEqual(last.lead.state, .finished)
        XCTAssertEqual(life, AgentRunLedger.seenLife)
        XCTAssertEqual(step(&ledger, last, isOver: true, after: 30), .leave)
        var here = AgentRunLedger(card: card(run))
        here.take([report([seen], after: 10)], from: [mac], at: start.addingTimeInterval(10))
        _ = here.step(from: card(run), isOver: false, at: start.addingTimeInterval(10)) { _ in true }
        let read = here.step(from: settling, isOver: false, at: start.addingTimeInterval(19)) { _ in true }
        XCTAssertEqual(read, .clear)
    }

    func testAnOldUnreadFailureNeverTakesOverTheCard() {
        let run = run(.running)
        var old = ended(self.run(.running), after: -86_400)
        old.state = .failed
        var ledger = AgentRunLedger(card: card(run))
        ledger.take([report([old, ended(run, after: 10)], after: 10)], from: [mac], at: start.addingTimeInterval(10))
        guard case .settle(let settling) = step(&ledger, card(run), after: 10) else { return XCTFail("Went at once") }
        XCTAssertEqual(settling.lead.id, run.id)
    }

    func testAnAnswerCountsBeforeItsMacSaysSo() {
        var asking = run(.needsYou)
        asking.question = .init(id: UUID(), summary: "", takesYesOrNo: true)
        var ledger = AgentRunLedger(card: card(asking))
        var replies = AgentRunReplies()
        replies.answer(asking)
        ledger.take([], from: [mac], replies: replies, at: start)
        XCTAssertEqual(shown(step(&ledger, card(asking), after: 1))?.lead.state, .running)
    }

    func testAStoppedRunIsNeitherAtWorkNorDoneAndGoesOnceItHolds() {
        let run = run(.running)
        var ledger = AgentRunLedger(card: card(run))
        var replies = AgentRunReplies()
        replies.stop(run, at: start.addingTimeInterval(10))
        // Its Mac's last word is still from before.
        ledger.take([report([run], after: 9)], from: [mac], replies: replies, at: start.addingTimeInterval(10))
        guard case .settle(let settling) = step(&ledger, card(run), after: 10) else { return XCTFail("Still at work") }
        XCTAssertEqual(settling.lead.isStopped, true)
        XCTAssertEqual(settling.lead.worked, 10)
        XCTAssertEqual(step(&ledger, settling, after: 19), .clear)
    }

    func testAChatStandsForItsSubagentsUnlessOneAsks() {
        var chat = run(.running)
        chat.waitsSince = start
        var helper = run(.running)
        helper.parentSessionID = chat.id
        var ledger = AgentRunLedger(card: card(chat))
        ledger.take([report([helper, chat], after: 1)], from: [mac], at: start.addingTimeInterval(1))
        let working = shown(step(&ledger, card(chat), after: 1))
        XCTAssertEqual(working?.lead.id, chat.id)
        XCTAssertEqual(working?.others, 0)
        (chat.state, chat.waitsSince, helper.state) = (.needsYou, nil, .needsYou)
        helper.question = .init(id: UUID(), summary: "", takesYesOrNo: true)
        ledger.take([report([chat, helper], after: 2)], from: [mac], at: start.addingTimeInterval(2))
        let asking = shown(step(&ledger, working, after: 2))
        XCTAssertEqual(asking?.lead.question, helper.question)
        XCTAssertEqual(asking?.others, 0)
    }

    func testReadingAnOldReportAgainDoesNotMakeItNew() {
        let run = run(.running)
        var ledger = AgentRunLedger(card: card(run))
        ledger.take([report([run], after: 60)], from: [mac], at: start.addingTimeInterval(600))
        XCTAssertEqual(
            shown(step(&ledger, card(run), after: 600))?.updatedAt, start.addingTimeInterval(60))
    }

    func testOpeningAnOutcomeSeenElsewhereTakesItsCardAway() {
        let run = run(.running)
        var ledger = AgentRunLedger(card: card(run))
        var seen = ended(run, after: 10)
        seen.isSeen = true
        ledger.take([report([seen], after: 10)], from: [mac], at: start.addingTimeInterval(10))
        XCTAssertEqual(step(&ledger, card(seen), isOver: true, after: 30), .leave)
        let opened = ledger.step(from: card(seen), isOver: true, at: start.addingTimeInterval(31)) { _ in true }
        XCTAssertEqual(opened, .clear)
    }

    func testACardAlwaysFitsWhatActivityKitTakes() throws {
        let runs = (0..<6).map { _ in
            var run = run(.running)
            run.title = String(repeating: "\"👩‍👩‍👧‍👦\\", count: 400)
            run.words = String(repeating: "\u{1}漢", count: 4000)
            run.workspaceName = run.title
            run.macName = run.title
            run.providerTitle = run.title
            return run
        }
        let state = try XCTUnwrap(AgentActivity.ContentState(of: runs))
        XCTAssertLessThan(try JSONEncoder().encode(state).count, 4096)
        XCTAssertEqual(state.others, 5)
    }

    // MARK: - Actions

    private func step(
        _ ledger: inout AgentRunLedger, _ card: AgentActivity.ContentState?, isOver: Bool = false,
        after seconds: TimeInterval
    ) -> AgentRunLedger.Step {
        ledger.step(from: card, isOver: isOver, at: start.addingTimeInterval(seconds)) { _ in false }
    }

    private func shown(_ step: AgentRunLedger.Step) -> AgentActivity.ContentState? {
        guard case .show(let state) = step else { return nil }
        return state
    }

    private func card(_ run: AgentRun) -> AgentActivity.ContentState? { .init(of: [run], at: start) }

    private func report(_ runs: [AgentRun], after seconds: TimeInterval) -> AgentRunReport {
        AgentRunReport(macID: mac, runs: runs, writtenAt: start.addingTimeInterval(seconds))
    }

    private func run(_ state: AgentRun.State) -> AgentRun {
        AgentRun(id: UUID(), turnID: UUID(), macID: mac, state: state, startedAt: start, changedAt: start)
    }

    private func ended(_ run: AgentRun, after seconds: TimeInterval) -> AgentRun {
        var run = run
        run.state = .finished
        run.changedAt = start.addingTimeInterval(seconds)
        return run
    }
}
