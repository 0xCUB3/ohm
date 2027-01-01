import XCTest

@testable import OhmMobile

/// The moves of `VersoStage`: where each one leads, what a window falls back to, and that nothing of Agents shows where
/// the window offers none.
@MainActor
final class VersoStageTests: XCTestCase {
    private let page = UUID(fixed: 1)
    private let space = UUID(fixed: 2)
    private let run = UUID(fixed: 3)
    private let subagent = UUID(fixed: 4)
    private let gone = UUID(fixed: 5)

    private var stages: [VersoStage] {
        [.web(page), .tabs(space), .agents, .chat(run), .chat(subagent), .drive(run), .chat(gone), .drive(gone)]
    }
    private var moves: [VersoStage.Move] {
        [.follow, .page, .tabs, .agents, .chat(run), .chat(gone), .drive(run), .drive(subagent), .back]
    }

    private func window() -> Window {
        Window(
            shownWebTabID: page, shownSpaceID: space, runs: [run, subagent], runsOnMacs: [run], parents: [subagent: run]
        )
    }

    func testTheAgentsButtonOpensThePagesRunOrElseEveryAgent() {
        var window = window()
        XCTAssertEqual(VersoStage.web(page).after(.agents, in: window), .agents)
        window.pageRunID = run
        XCTAssertEqual(VersoStage.web(page).after(.agents, in: window), .chat(run))
    }

    func testBackGoesOneStepAtATimeAndPageGoesStraightThere() {
        let window = window()
        XCTAssertEqual(VersoStage.drive(run).after(.back, in: window), .chat(run), "Hand Back returns to the run.")
        XCTAssertEqual(VersoStage.chat(subagent).after(.back, in: window), .chat(run))
        XCTAssertEqual(VersoStage.chat(run).after(.back, in: window), .agents)
        XCTAssertEqual(VersoStage.agents.after(.back, in: window), .web(page))
        for stage in stages {
            XCTAssertEqual(stage.after(.page, in: window), .web(page), "\(stage)")
            XCTAssertEqual(stage.after(.tabs, in: window), .tabs(space), "\(stage)")
        }
    }

    func testANotificationOpensItsRunFromAnywhereAndOneThatIsGoneMovesNothing() {
        let window = window()
        for stage in [VersoStage.web(page), .tabs(space), .agents, .chat(subagent), .drive(run)] {
            XCTAssertEqual(stage.after(.chat(run), in: window), .chat(run), "\(stage)")
            XCTAssertEqual(stage.after(.drive(run), in: window), .drive(run), "\(stage)")
            XCTAssertEqual(stage.after(.chat(gone), in: window), stage)
            XCTAssertEqual(stage.after(.drive(subagent), in: window), stage, "No Mac offers a screen for it.")
        }
    }

    func testWhatGoesAwayFallsBackOneStepAtATime() {
        var window = window()
        window.runsOnMacs = []
        XCTAssertEqual(VersoStage.drive(run).after(.follow, in: window), .chat(run))
        window.runs = []
        XCTAssertEqual(VersoStage.drive(run).after(.back, in: window), .agents, "Hand Back of a deleted run.")
        XCTAssertEqual(VersoStage.chat(run).after(.follow, in: window), .agents)

        window.shownWebTabID = gone
        XCTAssertEqual(VersoStage.web(page).after(.follow, in: window), .web(gone), "The tab the core chose instead.")
        window.shownWebTabID = nil
        XCTAssertEqual(VersoStage.web(page).after(.follow, in: window), .tabs(space), "The last tab closed.")
        XCTAssertEqual(VersoStage.agents.after(.page, in: window), .tabs(space))
        window.shownSpaceID = gone
        XCTAssertEqual(VersoStage.tabs(space).after(.follow, in: window), .tabs(gone))
    }

    /// Private Browsing and a locked Space offer no agents, whatever the window showed and whatever is asked of it.
    func testNothingOfAgentsShowsWhereNoneAreOffered() {
        var window = window()
        window.pageRunID = run
        window.offersAgents = false
        for stage in stages {
            for move in moves {
                let next = stage.after(move, in: window)
                XCTAssertTrue([.web(page), .tabs(space)].contains(next), "\(stage) \(move) led to \(next)")
            }
        }
        for stage in [VersoStage.agents, .chat(run), .drive(run)] {
            XCTAssertEqual(stage.after(.follow, in: window), .web(page))
        }
        XCTAssertEqual(VersoStage.web(page).after(.agents, in: window), .web(page))
    }
}

private struct Window: VersoPlace {
    var shownWebTabID: UUID?
    var shownSpaceID: UUID
    var offersAgents = true
    var pageRunID: UUID?
    var runs: Set<UUID>
    var runsOnMacs: Set<UUID>
    var parents: [UUID: UUID]

    func canShow(run id: UUID) -> Bool { runs.contains(id) }
    func canDrive(run id: UUID) -> Bool { runsOnMacs.contains(id) && runs.contains(id) }
    func parentRunID(of id: UUID) -> UUID? { parents[id] }
}
