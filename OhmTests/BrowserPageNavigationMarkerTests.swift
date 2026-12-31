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
    func testAnAddressOpenedThroughARedirectCachedWithoutCookiesSendsThem() async throws {
        let (server, page) = try await makePageWithARedirectCachedWithoutCookies()
        defer { server.stop() }
        // As the address field gives it, without the slash WebKit adds.
        let opened = server.url(host: "127.0.0.1", path: "")
        let home = server.url(host: "127.0.0.1", path: "/home")

        var request = URLRequest(url: opened)
        request.setValue("http://127.0.0.1/from", forHTTPHeaderField: "Referer")
        page.load(request)
        try await waitUntil(timeout: .seconds(5)) { page.webView.url == home && !page.webView.isLoading }

        let homeRequests = server.requests.filter { $0.path == "/home" }
        XCTAssertEqual(homeRequests.map { $0.headers["cookie"] }, ["login=1"])
        XCTAssertNotNil(homeRequests.first?.headers["referer"], "The request starts again as it was.")
        XCTAssertNil(page.live.failure)
        XCTAssertEqual(server.requests.filter { $0.path == "/" }.count, 1, "The address starts again only once.")
        XCTAssertEqual(
            page.webView.backForwardList.currentItem?.initialURL, server.url(host: "127.0.0.1", path: "/"))
        XCTAssertEqual(page.webView.backForwardList.backList.map(\.url.path), ["/sign-in"])

        page.goBack()
        try await waitUntil(timeout: .seconds(5)) { page.webView.url?.path == "/sign-in" && !page.webView.isLoading }
        XCTAssertEqual(page.webView.backForwardList.forwardList.map(\.url), [home])

        // A redirect WebKit cached with cookies leads to the one without them.
        try await cacheRedirectWithoutCookies(after: "/first", in: page)
        server.forgetRequests()
        page.load(server.url(host: "127.0.0.1", path: "/first"))
        try await waitUntil(timeout: .seconds(5)) { page.webView.url == home && !page.webView.isLoading }
        XCTAssertEqual(server.requests.map(\.path).filter { $0 != "/favicon.ico" }, ["/first", "/", "/home"])
        XCTAssertEqual(server.requests.first { $0.path == "/home" }?.headers["cookie"], "login=1")
    }

    /// A page's link follows the cached redirect, and isn't opened again as an
    /// address.
    func testALinkThroughARedirectCachedWithoutCookiesIsNotOpenedAsAnAddress() async throws {
        let (server, page) = try await makePageWithARedirectCachedWithoutCookies()
        defer { server.stop() }
        let home = server.url(host: "127.0.0.1", path: "/home")

        _ = try await page.webView.evaluateJavaScript("document.querySelector('a').click()")
        try await waitUntil(timeout: .seconds(5)) { page.webView.url == home && !page.webView.isLoading }

        let requests = server.requests.filter { $0.path != "/favicon.ico" }
        XCTAssertEqual(requests.map(\.path), ["/home"], "The link follows the redirect WebKit kept.")
        let site = try XCTUnwrap(requests.first?.headers["sec-fetch-site"])
        XCTAssertNotEqual(site, "none")
    }

    /// A request made without cookies on purpose goes through its redirect once.
    func testARequestOpenedWithoutCookiesIsNotSentAgain() async throws {
        let (server, page) = try await makePageWithARedirectCachedWithoutCookies()
        defer { server.stop() }
        var request = URLRequest(url: server.url(host: "127.0.0.1", path: "/first"))
        request.httpShouldHandleCookies = false
        request.cachePolicy = .reloadIgnoringLocalCacheData
        page.load(request)
        try await waitUntil(timeout: .seconds(5)) { page.webView.url?.path == "/home" && !page.webView.isLoading }
        XCTAssertEqual(server.requests.map(\.path).filter { $0 != "/favicon.ico" }, ["/first", "/", "/home"])
    }

    /// An address the page visited before is as new to the core started again
    /// as it was the first time, so its redirect still reaches the engine
    /// chosen for the site it leads to.
    func testAnAddressStartedAgainFollowsItsRedirectToTheSitesEngine() async throws {
        let (server, page) = try await makePageWithARedirectCachedWithoutCookies()
        defer { server.stop() }
        let core = try XCTUnwrap(pool).browser.core
        core.engines.register(IdleChromiumBinding(), isDefault: false)
        let site = try XCTUnwrap(SiteOrigin(url: server.url(host: "localhost", path: "/home")))
        try core.send(EditEngineRule(previousOrigin: nil, origin: site, engine: .chromium))
        try await cacheRedirectWithoutCookies(at: "/away", in: page)
        _ = try await page.webView.evaluateJavaScript("history.pushState(null, '', '/away')")
        let other = server.url(host: "127.0.0.1", path: "/other")
        page.load(other)
        try await waitUntil(timeout: .seconds(5)) { page.webView.url == other && !page.webView.isLoading }
        XCTAssertEqual(page.backHistory.first?.url.path, "/away")

        page.corePage.load(server.url(host: "127.0.0.1", path: "/away"))
        try await waitUntil(timeout: .seconds(5)) { page.corePage.state?.engine == .chromium }
        XCTAssertEqual(page.corePage.state?.engine, .chromium)
    }

    /// A signed-in page whose script fetched `/` without cookies, so WebKit
    /// keeps the redirect to `/home`. Only a store on disk keeps one.
    private func makePageWithARedirectCachedWithoutCookies() async throws -> (BrowserPrivacyHTTPServer, BrowserPage) {
        let server = try BrowserPrivacyHTTPServer()
        server.overrideResponse = { [unowned server] request in
            let away = server.url(host: "localhost", path: "/home").absoluteString
            let redirects = ["/first": "/", "/": "/home", "/away": away]
            guard let location = redirects[request.path] else {
                let cookie = request.path == "/sign-in" ? "Set-Cookie: login=1; Max-Age=86400\r\n" : ""
                return (
                    "200 OK", "Content-Type: text/html\r\nCache-Control: no-store\r\n\(cookie)",
                    Data("<title>Page</title><a href='/'>Home</a>".utf8)
                )
            }
            return ("301 Moved Permanently", "Location: \(location)\r\nCache-Control: max-age=31536000\r\n", Data())
        }
        try await server.start()
        let core = OhmKernel()
        core.engines.register(
            WebKitEngineBinding(
                keepsProfilesInMemory: false, sessionCookies: WebKitSessionCookieArchive(directory: nil)),
            isDefault: true)
        let page = try makePage(core: core)
        let store = page.webView.configuration.websiteDataStore
        let storeID = try XCTUnwrap(store.identifier)
        addTeardownBlock { @MainActor [weak self] in
            self?.pool = nil
            try? await WKWebsiteDataStore.remove(forIdentifier: storeID)
        }
        let signIn = server.url(host: "127.0.0.1", path: "/sign-in")
        page.load(signIn)
        try await waitUntil(timeout: .seconds(5)) { page.webView.url == signIn && !page.webView.isLoading }
        try await cacheRedirectWithoutCookies(in: page)
        server.forgetRequests()
        return (server, page)
    }

    /// Has the page's script fetch `path` with cookies, then `anonymous`
    /// without them, so WebKit keeps the redirect each met.
    private func cacheRedirectWithoutCookies(
        after path: String = "/home", at anonymous: String = "/", in page: BrowserPage
    ) async throws {
        _ = try await page.webView.callAsyncJavaScript(
            """
            await (await fetch(path)).text();
            await (await fetch(anonymous, { credentials: 'omit', cache: 'reload', mode: 'no-cors' })).text();
            """, arguments: ["path": path, "anonymous": anonymous], contentWorld: .page)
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

    private func makePage(core: OhmKernel = .hostingPages()) throws -> BrowserPage {
        let tab = TabState.Seed.startPage()
        let space = SpaceState.Seed(
            name: "Marker",
            symbol: "circle",
            accent: .indigo,
            folders: [],
            tabs: [tab]
        )
        let pool = BrowserPagePool(browser: .hostingPages(SessionState.Seed(spaces: [space]), core: core))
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
