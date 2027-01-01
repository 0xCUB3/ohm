import WebKit
import XCTest

@testable import Ohm

@MainActor
final class WebKitSessionCookieArchiveTests: XCTestCase {
    func testSaveLoadAndSiteAndProfileErasure() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ohm-session-cookies-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let archive = WebKitSessionCookieArchive(directory: directory)
        let profileID = UUID()
        let wide = SiteCookie(
            name: "wide", value: "1", domain: "youtube.com", hostOnly: false, path: "/",
            expires: nil, secure: false, httpOnly: false, sameSite: .lax, partition: nil)
        let other = SiteCookie(
            name: "theme", value: "dark", domain: "example.com", hostOnly: true, path: "/",
            expires: nil, secure: true, httpOnly: false, sameSite: .strict, partition: nil)

        archive.save([wide, other], for: profileID)
        XCTAssertEqual(archive.load(for: profileID), [wide, other])

        // Clearing youtube.com drops YouTube's session cookie and leaves unrelated sites intact.
        archive.removeSites(["www.youtube.com"], for: profileID)
        XCTAssertEqual(archive.load(for: profileID), [other])

        // Profile erasure removes the archive file completely.
        archive.remove(for: profileID)
        XCTAssertEqual(archive.load(for: profileID), [])
    }

    func testEphemeralArchiveNeverWritesToDisk() {
        let archive = WebKitSessionCookieArchive(directory: nil)
        let profileID = UUID()
        let cookie = SiteCookie(
            name: "wide", value: "1", domain: "youtube.com", hostOnly: false, path: "/",
            expires: nil, secure: false, httpOnly: false, sameSite: .lax, partition: nil)
        archive.save([cookie], for: profileID)
        XCTAssertEqual(archive.load(for: profileID), [])
    }

    func testMacUserAgentFallsBackToOSVersionWhenSafariVersionUnavailable() {
        let fallback = OperatingSystemVersion(majorVersion: 15, minorVersion: 4, patchVersion: 1)

        XCTAssertEqual(
            BrowserPlatformUserAgent.applicationName(safariVersion: "26.2", fallbackOSVersion: fallback),
            "Version/26.2 Safari/605.1.15"
        )
        XCTAssertEqual(
            BrowserPlatformUserAgent.applicationName(safariVersion: nil, fallbackOSVersion: fallback),
            "Version/15.4 Safari/605.1.15"
        )
        XCTAssertEqual(
            BrowserPlatformUserAgent.applicationName(safariVersion: "invalid", fallbackOSVersion: fallback),
            "Version/15.4 Safari/605.1.15"
        )
    }

    func testFirstLoadAwaitsInitialSessionCookieRestore() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ohm-session-cookie-restore-\(UUID().uuidString)", isDirectory: true)
        let profileID = UUID()
        removeStoreAfterTest(for: profileID)
        defer { try? FileManager.default.removeItem(at: directory) }

        let archive = WebKitSessionCookieArchive(directory: directory)
        let wide = SiteCookie(
            name: "wide", value: "1", domain: "youtube.com", hostOnly: false, path: "/",
            expires: nil, secure: false, httpOnly: false, sameSite: .lax, partition: nil)
        archive.save([wide], for: profileID)

        let binding = WebKitEngineBinding(keepsProfilesInMemory: false, sessionCookies: archive)
        let store = binding.store(for: profileID, isPrivate: false)
        let restore = try XCTUnwrap(binding.pendingSessionRestores[profileID])

        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = store
        let webView = WKWebView(frame: .zero, configuration: configuration)
        let delegate = NavigationCookieRecorder(store: store)
        webView.navigationDelegate = delegate

        let page = binding.keep(
            WebKitEnginePage(
                id: UUID(), profileID: profileID, webView: webView, contentRuleLists: [], isPrivate: false))
        let navigationStarted = expectation(description: "navigation starts after session cookie restore")
        delegate.onNavigation = { navigationStarted.fulfill() }

        LoadPage(pageID: page.id, url: "https://www.youtube.com/", entryID: nil).perform(on: binding)
        XCTAssertFalse(delegate.sawNavigation, "Initial load must wait for session cookie restoration")

        await restore.value
        await fulfillment(of: [navigationStarted], timeout: 5)
        XCTAssertNil(binding.pendingSessionRestores[profileID])
        let cookiesAtNavigation = await delegate.cookiesAtNavigation()
        XCTAssertTrue(
            cookiesAtNavigation.contains { $0.name == "wide" && $0.value == "1" && $0.domain.contains("youtube.com") },
            "Expected restored wide=1 cookie before first navigation, got: \(cookiesAtNavigation)"
        )
    }

    func testFlushDuringSessionCookieRestoreKeepsTheArchive() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ohm-session-cookie-flush-\(UUID().uuidString)", isDirectory: true)
        let profileID = UUID()
        removeStoreAfterTest(for: profileID)
        defer { try? FileManager.default.removeItem(at: directory) }
        let archive = WebKitSessionCookieArchive(directory: directory)
        let wide = SiteCookie(
            name: "wide", value: "1", domain: "youtube.com", hostOnly: false, path: "/",
            expires: nil, secure: false, httpOnly: false, sameSite: .lax, partition: nil)
        archive.save([wide], for: profileID)

        let binding = WebKitEngineBinding(keepsProfilesInMemory: false, sessionCookies: archive)
        _ = binding.store(for: profileID)
        await binding.flushPersistentData()

        XCTAssertEqual(archive.load(for: profileID).map(\.name), ["wide"])
    }

    /// A page can move to another engine before WebKit has its session cookies
    /// back, or before it opened the profile at all, and its sign-in may be one.
    func testASignInReadAfterARelaunchHoldsItsSessionCookies() async throws {
        let (archive, profileID) = savedSession()
        let read = ReadSiteCookies(
            profileID: profileID, host: "www.example.com", signInHosts: [], readingID: UUID())

        let opened = WebKitEngineBinding(keepsProfilesInMemory: false, sessionCookies: archive)
        let store = opened.store(for: profileID)
        XCTAssertNotNil(opened.pendingSessionRestores[profileID])
        let whileRestoring = await read.cookies(keptBy: opened)()
        XCTAssertEqual(whileRestoring, [Self.session])

        // A store only on disk is read beside the archive and never written to.
        for cookie in await store.httpCookieStore.allCookies() { await store.httpCookieStore.deleteCookie(cookie) }
        let unopened = WebKitEngineBinding(keepsProfilesInMemory: false, sessionCookies: archive)
        let fromDisk = await read.cookies(keptBy: unopened)()
        XCTAssertEqual(fromDisk, [Self.session])
        let written = await store.httpCookieStore.allCookies()
        XCTAssertEqual(written, [])
    }

    /// Clearing website data while WebKit still takes back its session cookies
    /// must not let them return once it is done.
    func testAnErasureDuringTheSessionCookieRestoreLeavesNone() async throws {
        let erasures: [@MainActor (UUID, WebKitEngineBinding) -> Void] = [
            { profileID, binding in
                EraseBrowsingData(
                    profileID: profileID, ephemeral: false, since: nil, categories: [.siteData], erasureID: UUID()
                ).perform(on: binding)
            },
            { profileID, binding in
                EraseSiteData(
                    profileID: profileID, ephemeral: false, hosts: ["example.com"], categories: [.siteData],
                    erasureID: UUID()
                ).perform(on: binding)
            },
        ]
        for erase in erasures {
            let (archive, profileID) = savedSession()
            let binding = WebKitEngineBinding(keepsProfilesInMemory: false, sessionCookies: archive)
            let store = binding.store(for: profileID)
            let restore = try XCTUnwrap(binding.pendingSessionRestores[profileID])
            erase(profileID, binding)
            await restore.value

            var left = await store.httpCookieStore.allCookies()
            for _ in 0..<100 where !left.isEmpty {
                try await Task.sleep(for: .milliseconds(20))
                left = await store.httpCookieStore.allCookies()
            }
            XCTAssertEqual(left, [])
            XCTAssertEqual(archive.load(for: profileID), [])
        }
    }

    private static let session = SiteCookie(
        name: "session", value: "1", domain: "example.com", hostOnly: false, path: "/",
        expires: nil, secure: true, httpOnly: true, sameSite: .lax, partition: nil)

    /// What a run that was signed in to example.com left for a new profile.
    private func savedSession() -> (WebKitSessionCookieArchive, UUID) {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ohm-session-cookie-sign-in-\(UUID().uuidString)", isDirectory: true)
        let profileID = UUID()
        removeStoreAfterTest(for: profileID)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let archive = WebKitSessionCookieArchive(directory: directory)
        archive.save([Self.session], for: profileID)
        return (archive, profileID)
    }

    /// A site rotates one cookie and expires another, then WebKit's networking
    /// process dies long before its own delayed write. The next rotation runs
    /// in the process WebKit starts in its place.
    func testCookiesAResponseChangesSurviveACrashSoonAfter() async throws {
        let profileID = UUID()
        removeStoreAfterTest(for: profileID)
        let server = try BrowserPrivacyHTTPServer()
        server.overrideResponse = { request in
            let cookies =
                request.path == "/sign-in"
                ? "Set-Cookie: token=old; Max-Age=86400\r\nSet-Cookie: gone=1; Max-Age=86400\r\n"
                : "Set-Cookie: token=\(request.path); Max-Age=86400\r\nSet-Cookie: gone=; Max-Age=0\r\n"
            return ("200 OK", "Content-Type: text/html\r\n\(cookies)", Data("ok".utf8))
        }
        try await server.start()
        defer { server.stop() }

        let binding = WebKitEngineBinding(
            keepsProfilesInMemory: false, sessionCookies: WebKitSessionCookieArchive(directory: nil))
        let store = binding.store(for: profileID)
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = store
        let webView = WKWebView(frame: .zero, configuration: configuration)
        func visit(_ path: String) async {
            let loaded = expectation(description: path)
            let delegate = NavigationFinish { loaded.fulfill() }
            webView.navigationDelegate = delegate
            webView.load(URLRequest(url: server.url(host: "127.0.0.1", path: path)))
            await fulfillment(of: [loaded], timeout: 5)
        }
        func networkProcess() throws -> pid_t {
            try XCTUnwrap(store.value(forKey: "_networkProcessIdentifier") as? NSNumber).int32Value
        }
        func crash() async throws {
            let process = try networkProcess()
            XCTAssertGreaterThan(process, 0)
            guard process > 0 else { return }
            kill(process, SIGKILL)
            for _ in 0..<100 where try networkProcess() == process { try await Task.sleep(for: .milliseconds(20)) }
        }

        await visit("/sign-in")
        await BrowserWebsiteDataStore.flushCookies(in: store)
        for rotation in ["/first", "/second"] {
            _ = binding.store(for: profileID)
            await visit(rotation)
            try await Task.sleep(for: .seconds(2))
            try await crash()
            let survivors = await store.httpCookieStore.allCookies().map { "\($0.name)=\($0.value)" }
            XCTAssertEqual(survivors, ["token=\(rotation)"])
        }
    }

    /// WebKit refuses to remove a store in use, so this waits until the test has let its store go.
    private func removeStoreAfterTest(for profileID: UUID) {
        let identifier = BrowserLaunchEnvironment.current.websiteDataStoreIdentifier(forProfileID: profileID)
        addTeardownBlock { @MainActor in
            for _ in 0..<100 {
                do { return try await WKWebsiteDataStore.remove(forIdentifier: identifier) } catch {
                    try await Task.sleep(for: .milliseconds(20))
                }
            }
            XCTFail("The test's website data store was never released")
        }
    }
}

@MainActor
private final class NavigationFinish: NSObject, WKNavigationDelegate {
    private let finished: () -> Void

    init(_ finished: @escaping () -> Void) {
        self.finished = finished
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { finished() }
}

@MainActor
private final class NavigationCookieRecorder: NSObject, WKNavigationDelegate {
    private let store: WKWebsiteDataStore
    private(set) var sawNavigation = false
    var onNavigation: (() -> Void)?
    private var snapshotTask: Task<[HTTPCookie], Never>?

    init(store: WKWebsiteDataStore) {
        self.store = store
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void
    ) {
        sawNavigation = true
        let cookieStore = store.httpCookieStore
        snapshotTask = Task { await cookieStore.allCookies() }
        onNavigation?()
        onNavigation = nil
        decisionHandler(.cancel)
    }

    func cookiesAtNavigation() async -> [HTTPCookie] {
        await snapshotTask?.value ?? []
    }
}
