import WebKit
import XCTest

@testable import Ohm

@MainActor
final class BrowserPageNavigationMarkerTests: XCTestCase {
    /// The pool of the page a test drives, which keeps its window and
    /// workspace open: a workspace that closes takes its pages with it.
    private var pool: BrowserPagePool?

    func testTheAppInitiatedMarkerIsConsumedByTheNavigationItAuthorized() throws {
        let page = try makePage()
        let fileURL = URL(fileURLWithPath: "/tmp/ohm-desktop-fixture.html")
        let replay = ReplayNavigationAction(url: fileURL)

        page.load(fileURL)
        XCTAssertTrue(
            page.isAppInitiated(replay),
            "The load Ohm just asked for is app-initiated until WebKit honors it."
        )

        page.webView(page.webView, didStartProvisionalNavigation: nil)

        XCTAssertFalse(
            page.isAppInitiated(replay),
            "Web content must not be able to replay a file URL Ohm once loaded."
        )
        XCTAssertEqual(
            SchemeHandling.disposition(
                for: fileURL,
                isAppInitiated: page.isAppInitiated(replay)
            ),
            .blocked
        )
    }

    func testGoingBackFromWebPageToLocalPDFSucceeds() async throws {
        let server = try BrowserPrivacyHTTPServer()
        server.overrideResponse = { _ in
            ("200 OK", "Content-Type: text/html; charset=utf-8\r\n", Data("<title>Target</title><p>Hello</p>".utf8))
        }
        try await server.start()
        defer { server.stop() }

        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ohm-pdf-back-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let pdfURL = dir.appendingPathComponent("sample.pdf")
        try Self.minimalPDFData.write(to: pdfURL)

        let page = try makePage()
        page.load(pdfURL)
        try await waitUntil(timeout: .seconds(5)) {
            page.webView.url?.standardizedFileURL == pdfURL.standardizedFileURL && !page.webView.isLoading
        }
        let targetURL = server.url(host: "127.0.0.1", path: "/from-pdf")
        page.load(targetURL)
        try await waitUntil(timeout: .seconds(5)) {
            page.webView.url == targetURL && !page.webView.isLoading
        }
        XCTAssertTrue(page.live.canGoBack, "History must keep the local PDF entry behind the web page.")
        page.goBack()
        try await waitUntil(timeout: .seconds(5)) {
            page.webView.url?.standardizedFileURL == pdfURL.standardizedFileURL && !page.webView.isLoading
        }
        XCTAssertEqual(page.webView.url?.standardizedFileURL, pdfURL.standardizedFileURL)
        XCTAssertNil(page.live.failure, "Going back to a local PDF must not fail or glitch.")
    }

    func testHandoffResumeEvaluatorWaitsWhileTypingAndResumesAfterCompletion() {
        let baseline = OhmHandoffResumeWatcher.PageState(
            url: "https://studentaid.gov/fafsa/invite", navigationCount: 2, dialogCount: 1, textLength: 420,
            textHead: "Confirm parent invite Send Invite", textTail: "Cancel Send Invite", isLoading: false,
            isTypingInTextField: false, isFocusedOnAuthOrCodeField: false, hasDigest: true)
        let afterModal = OhmHandoffResumeWatcher.PageState(
            url: "https://studentaid.gov/fafsa/invite", navigationCount: 2, dialogCount: 0, textLength: 510,
            textHead: "Invite Sent 8Y9GAY3 Continue", textTail: "Previous Continue", isLoading: false,
            isTypingInTextField: false, isFocusedOnAuthOrCodeField: false, hasDigest: true)

        // Never resumes while the handoff turn itself is still streaming.
        XCTAssertEqual(
            OhmHandoffResumeWatcher.evaluate(
                .init(
                    baseline: baseline, current: afterModal, userInteractedOnPage: true,
                    secondsSinceLastInteraction: 2.0, secondsSinceNavigation: nil, isTurnIdle: false)),
            .wait)
        // Never resumes on same URL without a user interaction on the page.
        XCTAssertEqual(
            OhmHandoffResumeWatcher.evaluate(
                .init(
                    baseline: baseline, current: afterModal, userInteractedOnPage: false,
                    secondsSinceLastInteraction: nil, secondsSinceNavigation: nil, isTurnIdle: true)),
            .wait)
        // Waits for the settle window right after clicking.
        XCTAssertEqual(
            OhmHandoffResumeWatcher.evaluate(
                .init(
                    baseline: baseline, current: afterModal, userInteractedOnPage: true,
                    secondsSinceLastInteraction: 0.4, secondsSinceNavigation: nil, isTurnIdle: true)),
            .wait)
        // Resumes once settled after dismissing the confirmation dialog.
        XCTAssertEqual(
            OhmHandoffResumeWatcher.evaluate(
                .init(
                    baseline: baseline, current: afterModal, userInteractedOnPage: true,
                    secondsSinceLastInteraction: 1.6, secondsSinceNavigation: nil, isTurnIdle: true)),
            .resume(changeDescription: "confirmation completed"))

        // Multi-step sign-in: navigating onto a 2FA code field waits instead of interrupting mid-code.
        let mfaScreen = OhmHandoffResumeWatcher.PageState(
            url: "https://studentaid.gov/fsa-id/sign-in/two-step", navigationCount: 3, dialogCount: 0, textLength: 200,
            textHead: "Enter verification code", textTail: "Continue", isLoading: false,
            isTypingInTextField: true, isFocusedOnAuthOrCodeField: true, hasDigest: true)
        XCTAssertEqual(
            OhmHandoffResumeWatcher.evaluate(
                .init(
                    baseline: baseline, current: mfaScreen, userInteractedOnPage: true,
                    secondsSinceLastInteraction: 5.0, secondsSinceNavigation: 2.0, isTurnIdle: true)),
            .wait)

        // Completing 2FA and landing on the post-login page resumes automatically.
        let signedIn = OhmHandoffResumeWatcher.PageState(
            url: "https://studentaid.gov/fafsa/dashboard", navigationCount: 4, dialogCount: 0, textLength: 640,
            textHead: "FAFSA Form 2027-28", textTail: "Continue", isLoading: false,
            isTypingInTextField: false, isFocusedOnAuthOrCodeField: false, hasDigest: true)
        XCTAssertEqual(
            OhmHandoffResumeWatcher.evaluate(
                .init(
                    baseline: baseline, current: signedIn, userInteractedOnPage: false,
                    secondsSinceLastInteraction: nil, secondsSinceNavigation: 1.5, isTurnIdle: true)),
            .resume(changeDescription: "navigated to https://studentaid.gov/fafsa/dashboard"))
    }

    private func waitUntil(timeout: Duration, condition: @escaping @MainActor () -> Bool) async throws {
        let deadline = ContinuousClock.now + timeout
        while !condition(), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(25))
        }
    }

    private static let minimalPDFData = Data(
        """
        %PDF-1.4
        1 0 obj << /Type /Catalog /Pages 2 0 R >> endobj
        2 0 obj << /Type /Pages /Kids [3 0 R] /Count 1 >> endobj
        3 0 obj << /Type /Page /Parent 2 0 R /MediaBox [0 0 200 200] >> endobj
        xref
        0 4
        0000000000 65535 f 
        0000000009 00000 n 
        0000000058 00000 n 
        0000000115 00000 n 
        trailer << /Size 4 /Root 1 0 R >>
        startxref
        190
        %%EOF
        """.utf8)

    private func makePage() throws -> BrowserPage {
        let tab = TabState.Seed.startPage()
        let space = SpaceState.Seed(
            name: "Marker",
            symbol: "circle",
            accent: .indigo,
            folders: [],
            tabs: [tab]
        )
        let pool = BrowserPagePool(browser: .hostingPages(SessionState.Seed(spaces: [space])))
        self.pool = pool
        pool.present(tab: tab.id, in: space.id)
        return try XCTUnwrap(pool.activePage)
    }

}

/// Stands in for a navigation web content asks for while naming a URL Ohm once
/// loaded itself. WebKit never lets an app build a real `WKNavigationAction`, and
/// the web source origin is what separates a replay from Ohm's own load.
private final class ReplayNavigationAction: WKNavigationAction,
    BrowserNavigationActionSourceOriginProviding
{
    private let stubRequest: URLRequest

    init(url: URL) {
        stubRequest = URLRequest(url: url)
        super.init()
    }

    override var request: URLRequest { stubRequest }
    override var navigationType: WKNavigationType { .other }
    override var targetFrame: WKFrameInfo? { nil }
    var browserSourceOrigin: SiteOrigin? {
        SiteOrigin(scheme: "https", host: "replay.ohm.test", port: 443)
    }
}
