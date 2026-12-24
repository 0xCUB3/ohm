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
        let storeIdentifier = BrowserLaunchEnvironment.current.websiteDataStoreIdentifier(forProfileID: profileID)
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
                id: UUID(), profileID: profileID, webView: webView, contentRuleLists: [],
                ownsUserContentController: true, isPrivate: false))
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
        try? await WKWebsiteDataStore.remove(forIdentifier: storeIdentifier)
    }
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
