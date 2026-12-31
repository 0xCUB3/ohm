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

    /// WebKit follows a cached redirect with the request that first met it,
    /// which a page's script may have sent without cookies.
    func testAPageAskedForWithoutCookiesLoadsWithThem() async throws {
        let server = try BrowserPrivacyHTTPServer()
        server.overrideResponse = { _ in
            (
                "200 OK", "Content-Type: text/html\r\nSet-Cookie: login=1; Max-Age=86400\r\n",
                Data("<title>Page</title>".utf8)
            )
        }
        try await server.start()
        defer { server.stop() }

        let page = try makePage()
        let signInURL = server.url(host: "127.0.0.1", path: "/sign-in")
        page.load(signInURL)
        try await waitUntil(timeout: .seconds(5)) { page.webView.url == signInURL && !page.webView.isLoading }
        let homeURL = server.url(host: "127.0.0.1", path: "/home")
        var request = URLRequest(url: homeURL)
        request.httpShouldHandleCookies = false
        page.webView.load(request)
        try await waitUntil(timeout: .seconds(5)) { page.live.documentURL == homeURL && !page.webView.isLoading }

        XCTAssertEqual(server.requests.filter { $0.path == "/home" }.map { $0.headers["cookie"] }, ["login=1"])
        XCTAssertNil(page.live.failure)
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
