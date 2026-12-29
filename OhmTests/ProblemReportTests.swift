import CoreGraphics
import XCTest

@testable import Ohm

/// What a problem report may carry out of Ohm.
@MainActor
final class ProblemReportTests: XCTestCase {
    // MARK: - Variables

    private let core = OhmKernel()
    private let address = "https://person:hunter2@www.example.com:8443/private/path?token=abc123#part"

    // MARK: - Actions - Privacy

    func testAPrivateWindowGivesNoSitePictureOrAsk() throws {
        let store = BrowserStore(seed: SessionState.Seed.preview, workspaceKind: .private)
        let access = BrowserSpaceAccessController(core: store.core)
        let privacy = ProblemReportDraft.Privacy(browser: store, spaceAccess: access)

        XCTAssertEqual(privacy, .privateBrowsing)
        try assertTellsNothing(draft(privacy))
    }

    func testALockedSpaceGivesNoSitePictureOrAsk() throws {
        var session = SessionState.Seed.preview
        for index in session.spaces.indices {
            session.spaces[index].settings.accessPolicy = .deviceOwnerAuthentication
        }
        let store = BrowserStore(seed: session)
        let access = BrowserSpaceAccessController(core: store.core)
        let privacy = ProblemReportDraft.Privacy(browser: store, spaceAccess: access)

        XCTAssertEqual(privacy, .locked)
        try assertTellsNothing(draft(privacy))
    }

    func testAPrivateOrLockedPagesFailureIsNeverRecorded() throws {
        let recorder = ProblemReportRecorder()
        var session = SessionState.Seed.preview
        session.spaces[0].settings.accessPolicy = .deviceOwnerAuthentication
        for store in [BrowserStore(seed: session), BrowserStore(seed: .preview, workspaceKind: .private)] {
            let space = try XCTUnwrap(store.spaceModels.first)
            let workspace = try XCTUnwrap(store.workspaceModel)
            recorder.record(.rendererStopped, in: space.id, of: workspace.id, state: store.core.state)
        }
        XCTAssertTrue(recorder.recent(excluding: []).isEmpty)

        let open = BrowserStore(seed: .preview)
        let space = try XCTUnwrap(open.spaceModels.first)
        recorder.record(
            .rendererStopped, in: space.id, of: try XCTUnwrap(open.workspaceModel).id, state: open.core.state)
        XCTAssertEqual(recorder.recent(excluding: []).count, 1)
        XCTAssertTrue(recorder.recent(excluding: [space.id]).isEmpty, "A Space that locked since tells nothing")
    }

    func testOnlyTheHostLeavesAndOnlyWhenAdded() throws {
        let draft = draft(.open)

        XCTAssertEqual(draft.siteHost, "www.example.com")
        XCTAssertNil(draft.report(note: "", includesSiteHost: false).siteHost)
        let report = draft.report(note: "", includesSiteHost: true)
        for text in try everyFormat(of: report) {
            XCTAssertTrue(text.contains("www.example.com"))
            for secret in ["person", "hunter2", "8443", "private/path", "token", "abc123", "#part"] {
                XCTAssertFalse(text.contains(secret), "\(secret) left Ohm")
            }
        }
    }

    func testTheAsksOwnWordsStayBehind() throws {
        let report = draft(.open).report(note: "", includesSiteHost: false)

        XCTAssertEqual(report.askSummary?.outcome, "Ask failed overloaded")
        XCTAssertEqual(report.askSummary?.tools, ["Ask tool command failed in 3s"])
        for text in try everyFormat(of: report) {
            for secret in ["my prompt", "my reply", "secret_tool", "/Users/", "529"] {
                XCTAssertFalse(text.contains(secret), "\(secret) left Ohm")
            }
        }
    }

    func testTheNoteLosesItsSecrets() throws {
        let token = "ghp_" + String(repeating: "a1B2", count: 9)
        let report = draft(.open).report(
            note: "  It broke with \(token) and password: hunter2!x  ", includesSiteHost: false)

        XCTAssertTrue(report.note.hasPrefix("It broke with [REDACTED]"))
        for text in try everyFormat(of: report) {
            XCTAssertFalse(text.contains(token))
            XCTAssertFalse(text.contains("hunter2"))
        }
    }

    // MARK: - Actions - Recorder

    func testTheRecorderKeepsAHundredEventsOfTheLastThirtySeconds() {
        let recorder = ProblemReportRecorder()
        let start = ContinuousClock.now
        for index in 0..<150 {
            recorder.record(
                .pageFailed(.timedOut, code: Int64(index)), in: [], at: start + .milliseconds(index * 100))
        }

        let kept = recorder.recent(excluding: [], at: start + .seconds(15))
        XCTAssertEqual(kept.count, 100)
        XCTAssertEqual(kept.first?.event, .pageFailed(.timedOut, code: 50))
        XCTAssertEqual(kept.last?.event, .pageFailed(.timedOut, code: 149))

        // The last came 14.9 seconds in, so half a minute after 10 seconds only the ones since are left.
        XCTAssertEqual(
            recorder.recent(excluding: [], at: start + .seconds(40)).first?.event, .pageFailed(.timedOut, code: 100))
        XCTAssertTrue(recorder.recent(excluding: [], at: start + .seconds(60)).isEmpty)
    }

    // MARK: - Actions - Formats

    func testTheSignatureFollowsTheFailureAlone() {
        func id(_ event: ProblemReportEvent, note: String = "", secondsAgo: Int = 1, host: Bool = false) -> String {
            draft(.open, events: [.init(event: event, secondsAgo: secondsAgo)])
                .report(note: note, includesSiteHost: host).id
        }
        let first = id(.pageFailed(.timedOut, code: -1001))

        XCTAssertEqual(first, id(.pageFailed(.timedOut, code: -1001), note: "Slow", secondsAgo: 20, host: true))
        XCTAssertNotEqual(first, id(.pageFailed(.offline, code: -1009)))
        XCTAssertNotEqual(first, id(.rendererStopped))
    }

    func testTheIssueAddressStaysShortAndClean() throws {
        let token = "ghp_" + String(repeating: "a1B2", count: 9)
        let events = (0..<100).map { index in
            ProblemReport.Event(event: .pageFailed(.timedOut, code: Int64(index)), secondsAgo: 1)
        }
        let notes = [
            "\(token) 1+1 & #2", String(repeating: "Größe 🧑‍🧑‍🧒 \(token) ", count: 2_000),
            "e" + String(repeating: "\u{301}", count: 20_000),
        ]
        for note in notes {
            let url = draft(.open, events: events).report(note: note, includesSiteHost: true).githubIssueURL()

            XCTAssertLessThanOrEqual(url.absoluteString.utf8.count, ProblemReport.maximumURLLength)
            XCTAssertTrue(url.absoluteString.hasPrefix("https://github.com/0xCUB3/Ohm/issues/new?title="))
            XCTAssertFalse(url.absoluteString.contains("ghp_"))
            XCTAssertFalse(url.absoluteString.contains("+"), "GitHub reads a plus sign as a space")
        }
        let short = draft(.open).report(note: notes[0], includesSiteHost: true)
        let body = URLComponents(url: short.githubIssueURL(), resolvingAgainstBaseURL: false)?
            .queryItems?.first { $0.name == "body" }?.value
        XCTAssertEqual(body, short.markdownSummary())
    }

    // MARK: - Actions - Fixtures

    /// A window's draft with everything a report could take: a page's address, a picture and a failed turn of Ask.
    private func draft(
        _ privacy: ProblemReportDraft.Privacy, events: [ProblemReport.Event] = []
    ) -> ProblemReportDraft {
        let start = Date(timeIntervalSince1970: 0)
        var step = BrowserAskStep(id: "1", toolName: "secret_tool", detail: "/Users/person/file", kind: .command)
        step.isFinished = true
        step.isError = true
        step.startedAt = start
        step.finishedAt = start.addingTimeInterval(3)
        var turn = BrowserAskTurn(id: UUID(), prompt: "my prompt")
        turn.reply = "my reply"
        turn.state = .failed("529 overloaded at /Users/person")
        turn.steps = [step]
        var draft = ProblemReportDraft(
            privacy: privacy, platform: .macOS, layout: .sidebar, engine: .webKit, contentBlocking: true,
            link: URL(string: address).map(core.linkToCopy), turn: turn, events: events)
        let picture = CGContext(
            data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?.makeImage()
        XCTAssertNotNil(picture)
        draft.attach(picture)
        return draft
    }

    private func assertTellsNothing(_ draft: ProblemReportDraft) throws {
        XCTAssertNil(draft.siteHost)
        XCTAssertNil(draft.screenshot)
        let report = draft.report(note: "", includesSiteHost: true)
        XCTAssertNil(report.engine)
        XCTAssertNil(report.contentBlocking)
        XCTAssertNil(report.siteHost)
        XCTAssertNil(report.askSummary)
        XCTAssertTrue(report.events.isEmpty)
        for text in try everyFormat(of: report) {
            XCTAssertFalse(text.contains("example.com"))
            XCTAssertFalse(text.contains("Engine:"))
            XCTAssertFalse(text.contains("Content blocking:"))
        }
        // The same window with nothing to hide does tell, so the fixture proves something.
        XCTAssertNotNil(self.draft(.open).screenshot)
    }

    /// The report in every form that leaves Ohm, an address decoded.
    private func everyFormat(of report: ProblemReport) throws -> [String] {
        [
            report.markdownSummary(),
            try XCTUnwrap(report.githubIssueURL().absoluteString.removingPercentEncoding),
        ]
    }
}
