import XCTest

@testable import Ohm

@MainActor
final class OhmHandoffResumeWatcherTests: XCTestCase {
    private var pool: BrowserPagePool?

    func testEvaluatorGuardsUnattendedRedirectsAuthScreensAndCaptchas() {
        let modalBaseline = OhmHandoffResumeWatcher.PageState(
            url: "https://studentaid.gov/fafsa/invite", navigationCount: 2, dialogCount: 1, textLength: 420,
            textHead: "Confirm parent invite Send Invite", textTail: "Cancel Send Invite", isLoading: false,
            isTypingInTextField: false, hasVisibleAuthInput: false, hasUnsolvedCaptcha: false, hasDigest: true)
        let afterModalClosed = OhmHandoffResumeWatcher.PageState(
            url: "https://studentaid.gov/fafsa/invite", navigationCount: 2, dialogCount: 0, textLength: 510,
            textHead: "Invite Sent 8Y9GAY3 Continue", textTail: "Previous Continue", isLoading: false,
            isTypingInTextField: false, hasVisibleAuthInput: false, hasUnsolvedCaptcha: false, hasDigest: true)
        let extraDialogOpened = OhmHandoffResumeWatcher.PageState(
            url: "https://studentaid.gov/fafsa/invite", navigationCount: 2, dialogCount: 2, textLength: 560,
            textHead: "Confirm parent invite Send Invite Are you sure you want to proceed?",
            textTail: "Dismiss Confirm", isLoading: false,
            isTypingInTextField: false, hasVisibleAuthInput: false, hasUnsolvedCaptcha: false, hasDigest: true)

        // Never resumes while the handoff turn is running, without user interaction, or when a dialog opens.
        XCTAssertEqual(
            OhmHandoffResumeWatcher.evaluate(
                .init(
                    baseline: modalBaseline, current: afterModalClosed, userInteractedOnPage: true,
                    secondsSinceLastInteraction: 2.0, secondsSinceNavigation: nil, isTurnIdle: false)),
            .wait)
        XCTAssertEqual(
            OhmHandoffResumeWatcher.evaluate(
                .init(
                    baseline: modalBaseline, current: afterModalClosed, userInteractedOnPage: false,
                    secondsSinceLastInteraction: nil, secondsSinceNavigation: nil, isTurnIdle: true)),
            .wait)
        XCTAssertEqual(
            OhmHandoffResumeWatcher.evaluate(
                .init(
                    baseline: modalBaseline, current: extraDialogOpened, userInteractedOnPage: true,
                    secondsSinceLastInteraction: 2.0, secondsSinceNavigation: nil, isTurnIdle: true)),
            .wait)
        XCTAssertEqual(
            OhmHandoffResumeWatcher.evaluate(
                .init(
                    baseline: modalBaseline, current: afterModalClosed, userInteractedOnPage: true,
                    secondsSinceLastInteraction: 1.6, secondsSinceNavigation: nil, isTurnIdle: true)),
            .resume(changeDescription: "a dialog closed"))

        // Unattended redirect on a non-auth page does not wake the chat.
        let dashboard = OhmHandoffResumeWatcher.PageState(
            url: "https://studentaid.gov/fafsa/dashboard?code=secret-token", navigationCount: 3, dialogCount: 0,
            textLength: 640, textHead: "FAFSA Form", textTail: "Continue", isLoading: false,
            isTypingInTextField: false, hasVisibleAuthInput: false, hasUnsolvedCaptcha: false, hasDigest: true)
        XCTAssertEqual(
            OhmHandoffResumeWatcher.evaluate(
                .init(
                    baseline: modalBaseline, current: dashboard, userInteractedOnPage: false,
                    secondsSinceLastInteraction: nil, secondsSinceNavigation: 2.0, isTurnIdle: true)),
            .wait)

        // Multi-step sign-in: navigating onto an unfocused visible password/2FA screen waits; completing it resumes
        // without leaking the URL or query string.
        let authBaseline = OhmHandoffResumeWatcher.PageState(
            url: "https://studentaid.gov/sign-in", navigationCount: 1, dialogCount: 0, textLength: 200,
            textHead: "Sign in", textTail: "Continue", isLoading: false, isTypingInTextField: false,
            hasVisibleAuthInput: true, hasUnsolvedCaptcha: false, hasDigest: true)
        let mfaScreen = OhmHandoffResumeWatcher.PageState(
            url: "https://studentaid.gov/sign-in/two-step", navigationCount: 2, dialogCount: 0, textLength: 210,
            textHead: "Enter verification code", textTail: "Continue", isLoading: false, isTypingInTextField: false,
            hasVisibleAuthInput: true, hasUnsolvedCaptcha: false, hasDigest: true)
        XCTAssertEqual(
            OhmHandoffResumeWatcher.evaluate(
                .init(
                    baseline: authBaseline, current: mfaScreen, userInteractedOnPage: true,
                    secondsSinceLastInteraction: 2.0, secondsSinceNavigation: 2.0, isTurnIdle: true)),
            .wait)
        XCTAssertEqual(
            OhmHandoffResumeWatcher.evaluate(
                .init(
                    baseline: authBaseline, current: dashboard, userInteractedOnPage: false,
                    secondsSinceLastInteraction: nil, secondsSinceNavigation: 1.5, isTurnIdle: true)),
            .resume(changeDescription: "the page navigated"))

        // Solving a same-page CAPTCHA resumes once the challenge clears.
        let captchaBaseline = OhmHandoffResumeWatcher.PageState(
            url: "https://example.com/verify", navigationCount: 1, dialogCount: 0, textLength: 100,
            textHead: "Verify you are human", textTail: "Submit", isLoading: false, isTypingInTextField: false,
            hasVisibleAuthInput: false, hasUnsolvedCaptcha: true, hasDigest: true)
        let captchaSolved = OhmHandoffResumeWatcher.PageState(
            url: "https://example.com/verify", navigationCount: 1, dialogCount: 0, textLength: 100,
            textHead: "Verify you are human", textTail: "Submit", isLoading: false, isTypingInTextField: false,
            hasVisibleAuthInput: false, hasUnsolvedCaptcha: false, hasDigest: true)
        let captchaSolvedWithPassword = OhmHandoffResumeWatcher.PageState(
            url: "https://example.com/verify", navigationCount: 1, dialogCount: 0, textLength: 100,
            textHead: "Verify you are human", textTail: "Submit", isLoading: false, isTypingInTextField: false,
            hasVisibleAuthInput: true, hasUnsolvedCaptcha: false, hasDigest: true)
        let failedCaptchaDigest = OhmHandoffResumeWatcher.PageState.fallback(
            url: "https://example.com/verify", navigationCount: 1, isLoading: false)
        let failedAuthNavDigest = OhmHandoffResumeWatcher.PageState.fallback(
            url: "https://studentaid.gov/sign-in/two-step", navigationCount: 2, isLoading: false)
        XCTAssertEqual(
            OhmHandoffResumeWatcher.evaluate(
                .init(
                    baseline: captchaBaseline, current: captchaBaseline, userInteractedOnPage: true,
                    secondsSinceLastInteraction: 2.0, secondsSinceNavigation: nil, isTurnIdle: true)),
            .wait)
        XCTAssertEqual(
            OhmHandoffResumeWatcher.evaluate(
                .init(
                    baseline: captchaBaseline, current: captchaSolvedWithPassword, userInteractedOnPage: true,
                    secondsSinceLastInteraction: 2.0, secondsSinceNavigation: nil, isTurnIdle: true)),
            .wait)
        XCTAssertEqual(
            OhmHandoffResumeWatcher.evaluate(
                .init(
                    baseline: captchaBaseline, current: failedCaptchaDigest, userInteractedOnPage: true,
                    secondsSinceLastInteraction: 2.0, secondsSinceNavigation: nil, isTurnIdle: true)),
            .wait)
        XCTAssertEqual(
            OhmHandoffResumeWatcher.evaluate(
                .init(
                    baseline: authBaseline, current: failedAuthNavDigest, userInteractedOnPage: true,
                    secondsSinceLastInteraction: 2.0, secondsSinceNavigation: 2.0, isTurnIdle: true)),
            .wait)
        XCTAssertEqual(
            OhmHandoffResumeWatcher.evaluate(
                .init(
                    baseline: captchaBaseline, current: captchaSolved, userInteractedOnPage: true,
                    secondsSinceLastInteraction: 1.6, secondsSinceNavigation: nil, isTurnIdle: true)),
            .resume(changeDescription: "the verification challenge updated"))
    }

    func testLifecycleWaitsForFinishAndCancelsOnRevokedAccessOrFailedTurn() async throws {
        let tab = TabState.Seed.startPage()
        let space = SpaceState.Seed(
            name: "Handoff", symbol: "circle", accent: .indigo, folders: [], tabs: [tab])
        let pool = BrowserPagePool(browser: .hostingPages(SessionState.Seed(spaces: [space])))
        self.pool = pool
        pool.present(tab: tab.id, in: space.id)
        let page = try XCTUnwrap(pool.activePage)

        var allowed = true
        var idle = false
        var changeCount = 0
        let watcher = OhmHandoffResumeWatcher(
            resolvePage: { $0 == tab.id ? page : nil },
            isPageAllowed: { _, candidate in allowed && candidate == tab.id },
            isThreadIdle: { _ in idle },
            onChanged: { changeCount += 1 },
            onReady: { _ in XCTFail("Should not fire without a completed page change") })

        let threadID = UUID()
        let turnID = UUID()
        watcher.arm(threadID: threadID, turnID: turnID, tabID: tab.id, reason: "Sign in", generation: 1)
        XCTAssertTrue(watcher.pendingWatches(in: threadID).isEmpty, "Hidden until the turn finishes")

        // Marking completed starts polling only once finish runs, and busy post-turn hooks do not cancel it.
        watcher.markTurnCompleted(threadID: threadID, turnID: turnID)
        XCTAssertTrue(watcher.pendingWatches(in: threadID).isEmpty)
        watcher.activateOrCancelOnFinish(threadID: threadID, turnID: turnID)
        XCTAssertEqual(watcher.pendingWatches(in: threadID).count, 1)
        try await Task.sleep(for: .milliseconds(650))
        XCTAssertEqual(
            watcher.pendingWatches(in: threadID).count, 1,
            "Temporarily busy thread must keep watching rather than cancelling")

        // Revoking tab access cancels the watch cleanly on the next poll.
        idle = true
        allowed = false
        try await Task.sleep(for: .milliseconds(650))
        XCTAssertTrue(watcher.pendingWatches(in: threadID).isEmpty)
        XCTAssertGreaterThanOrEqual(changeCount, 2)

        // A turn that ends without markTurnCompleted drops its armed watch immediately on finish.
        allowed = true
        let failedTurn = UUID()
        watcher.arm(threadID: threadID, turnID: failedTurn, tabID: tab.id, reason: "Sign in", generation: 2)
        watcher.activateOrCancelOnFinish(threadID: threadID, turnID: failedTurn)
        XCTAssertTrue(watcher.pendingWatches(in: threadID).isEmpty)
        watcher.cancelAll()
    }

    func testLifecycleFiresReadyOnceAndClearsWatchAfterRealPageUpdate() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "ohm-handoff-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let htmlURL = dir.appending(path: "handoff.html")
        try """
        <html><body><div id="status">Confirm invite</div><dialog open>Send Invite?</dialog></body></html>
        """.write(to: htmlURL, atomically: true, encoding: .utf8)

        let tab = TabState.Seed.startPage()
        let space = SpaceState.Seed(
            name: "Handoff", symbol: "circle", accent: .indigo, folders: [], tabs: [tab])
        let pool = BrowserPagePool(browser: .hostingPages(SessionState.Seed(spaces: [space])))
        self.pool = pool
        pool.present(tab: tab.id, in: space.id)
        let page = try XCTUnwrap(pool.activePage)
        page.load(htmlURL)
        for _ in 0..<40
        where page.live.isLoading || page.live.documentURL?.standardizedFileURL != htmlURL.standardizedFileURL {
            try await Task.sleep(for: .milliseconds(50))
        }

        var events: [OhmHandoffResumeWatcher.WakeEvent] = []
        let watcher = OhmHandoffResumeWatcher(
            resolvePage: { $0 == tab.id ? page : nil },
            isPageAllowed: { _, candidate in candidate == tab.id },
            isThreadIdle: { _ in true },
            onChanged: {},
            onReady: { events.append($0) })

        let threadID = UUID()
        let turnID = UUID()
        watcher.arm(threadID: threadID, turnID: turnID, tabID: tab.id, reason: "Click Send Invite", generation: 7)
        try await Task.sleep(for: .milliseconds(250))
        watcher.markTurnCompleted(threadID: threadID, turnID: turnID)
        watcher.activateOrCancelOnFinish(threadID: threadID, turnID: turnID)
        XCTAssertEqual(watcher.pendingWatches(in: threadID).count, 1)

        // Close the dialog and update page text after recording user interaction settled >1.5s ago.
        _ = await page.enginePage.evaluate(
            "(() => { document.querySelector('dialog')?.remove(); document.getElementById('status').textContent = 'Invite Sent'; return 'ok'; })()",
            in: .agent, timeout: .seconds(2))
        watcher.noteInteractionForTesting(threadID: threadID, at: ContinuousClock.now.advanced(by: .seconds(-2)))

        for _ in 0..<20 where events.isEmpty {
            try await Task.sleep(for: .milliseconds(150))
        }
        XCTAssertEqual(events.count, 1)
        XCTAssertEqual(events.first?.changeDescription, "a dialog closed")
        XCTAssertEqual(events.first?.generation, 7)
        XCTAssertTrue(watcher.pendingWatches(in: threadID).isEmpty)

        // Confirm it never fires a second time.
        try await Task.sleep(for: .milliseconds(650))
        XCTAssertEqual(events.count, 1)
        watcher.cancelAll()
    }
}
