import Foundation
import WebKit
import XCTest

@testable import Ohm

final class BrowserNavigationPolicyTests: XCTestCase {
    func testExternalSchemeNavigationIntentOutranksDownloadsAndNewTabs() throws {
        let mailURL = try XCTUnwrap(URL(string: "mailto:person@example.com"))

        XCTAssertEqual(
            BrowserNavigationDecision.classify(
                url: mailURL,
                hasTargetFrame: false,
                shouldPerformDownload: true
            ),
            .handOffToSystem(mailURL)
        )
        XCTAssertEqual(
            BrowserNavigationDecision.classify(
                url: try XCTUnwrap(URL(string: "javascript:alert(1)")),
                hasTargetFrame: true,
                shouldPerformDownload: false
            ),
            .blockScheme
        )
        XCTAssertEqual(
            BrowserNavigationDecision.classify(
                url: try XCTUnwrap(URL(string: "https://example.com/next")),
                hasTargetFrame: true,
                shouldPerformDownload: false
            ),
            .allow
        )
    }

    func testAppInitiatedAndHistoryNavigationsIgnoreShouldPerformDownload() throws {
        let youtubeURL = try XCTUnwrap(URL(string: "https://www.youtube.com/"))

        XCTAssertEqual(
            BrowserNavigationDecision.classify(
                url: youtubeURL,
                hasTargetFrame: true,
                shouldPerformDownload: true,
                isAppInitiated: true,
                navigationType: .other
            ),
            .allow
        )
        XCTAssertEqual(
            BrowserNavigationDecision.classify(
                url: youtubeURL,
                hasTargetFrame: true,
                shouldPerformDownload: true,
                isAppInitiated: false,
                navigationType: .backForward
            ),
            .allow
        )
        XCTAssertEqual(
            BrowserNavigationDecision.classify(
                url: youtubeURL,
                hasTargetFrame: true,
                shouldPerformDownload: true,
                isAppInitiated: false,
                navigationType: .reload
            ),
            .allow
        )
        XCTAssertEqual(
            BrowserNavigationDecision.classify(
                url: youtubeURL,
                hasTargetFrame: true,
                shouldPerformDownload: true,
                isAppInitiated: true,
                navigationType: .linkActivated
            ),
            .download
        )
        XCTAssertEqual(
            BrowserNavigationDecision.classify(
                url: youtubeURL,
                hasTargetFrame: true,
                shouldPerformDownload: true,
                isAppInitiated: false,
                navigationType: .linkActivated
            ),
            .download
        )
        XCTAssertEqual(
            BrowserNavigationDecision.classify(
                url: youtubeURL,
                hasTargetFrame: true,
                shouldPerformDownload: true,
                isAppInitiated: false,
                navigationType: .other
            ),
            .download
        )
    }

    func testAppInitiatedRedirectProtectsWebLoadsWithoutWideningFileScheme() throws {
        let youtubeRoot = try XCTUnwrap(URL(string: "https://youtube.com/"))
        let youtubeWWW = try XCTUnwrap(URL(string: "https://www.youtube.com/"))
        let evilURL = try XCTUnwrap(URL(string: "https://evil.example/"))
        let fileURL = URL(fileURLWithPath: "/tmp/ohm-redirect-fixture.html")

        XCTAssertTrue(BrowserNavigationDecision.sameRegistrableSite(youtubeWWW, as: youtubeRoot))
        XCTAssertFalse(BrowserNavigationDecision.sameRegistrableSite(evilURL, as: youtubeRoot))
        XCTAssertFalse(BrowserNavigationDecision.sameRegistrableSite(fileURL, as: youtubeRoot))
        XCTAssertFalse(
            BrowserNavigationDecision.sameRegistrableSite(
                try XCTUnwrap(URL(string: "http://10.0.0.1/")),
                as: try XCTUnwrap(URL(string: "http://10.0.0.2/"))
            )
        )
        XCTAssertFalse(
            BrowserNavigationDecision.sameRegistrableSite(
                try XCTUnwrap(URL(string: "http://192.168.1.1/")),
                as: try XCTUnwrap(URL(string: "http://10.0.1.1/"))
            )
        )
        XCTAssertTrue(
            BrowserNavigationDecision.sameRegistrableSite(
                try XCTUnwrap(URL(string: "http://10.0.0.1/")),
                as: try XCTUnwrap(URL(string: "http://10.0.0.1/path"))
            )
        )
        XCTAssertFalse(
            BrowserNavigationDecision.sameRegistrableSite(
                try XCTUnwrap(URL(string: "http://[::1]/")),
                as: try XCTUnwrap(URL(string: "http://[::2]/"))
            )
        )
        XCTAssertFalse(
            BrowserNavigationDecision.sameRegistrableSite(
                try XCTUnwrap(URL(string: "http://a.localhost/")),
                as: try XCTUnwrap(URL(string: "http://b.localhost/"))
            )
        )
        XCTAssertFalse(
            BrowserNavigationDecision.sameRegistrableSite(
                try XCTUnwrap(URL(string: "https://a.github.io/")),
                as: try XCTUnwrap(URL(string: "https://b.github.io/"))
            )
        )
        XCTAssertFalse(
            BrowserNavigationDecision.sameRegistrableSite(
                try XCTUnwrap(URL(string: "https://a.vercel.app/")),
                as: try XCTUnwrap(URL(string: "https://b.vercel.app/"))
            )
        )
        let distinctTenantPairs = [
            ("https://a.blogspot.com/", "https://b.blogspot.com/"),
            ("https://a.blogspot.jp/", "https://b.blogspot.jp/"),
            ("https://a.blogspot.co.uk/", "https://b.blogspot.co.uk/"),
            ("https://a.gitlab.io/", "https://b.gitlab.io/"),
            ("https://a.storage.googleapis.com/", "https://b.storage.googleapis.com/"),
            ("https://a.wordpress.com/", "https://b.wordpress.com/"),
            ("https://a.azurestaticapps.net/", "https://b.azurestaticapps.net/"),
            ("https://a.s3.amazonaws.com/", "https://b.s3.amazonaws.com/"),
            ("https://a.ne.jp/", "https://b.ne.jp/"),
            ("https://a.co.jp/", "https://b.co.jp/"),
            ("https://a.co.zw/", "https://b.co.zw/"),
        ]
        for (lhs, rhs) in distinctTenantPairs {
            XCTAssertFalse(
                BrowserNavigationDecision.sameRegistrableSite(
                    try XCTUnwrap(URL(string: lhs)),
                    as: try XCTUnwrap(URL(string: rhs))
                ),
                "\(lhs) and \(rhs) must not match as the same registrable site"
            )
        }
        XCTAssertTrue(
            BrowserNavigationDecision.sameRegistrableSite(
                try XCTUnwrap(URL(string: "https://sub.a.ne.jp/")),
                as: try XCTUnwrap(URL(string: "https://a.ne.jp/"))
            )
        )
        XCTAssertTrue(
            BrowserNavigationDecision.sameRegistrableSite(
                try XCTUnwrap(URL(string: "https://go.io/")),
                as: try XCTUnwrap(URL(string: "https://www.go.io/"))
            )
        )
        XCTAssertEqual(
            BrowserNavigationDecision.classify(
                url: youtubeWWW,
                hasTargetFrame: true,
                shouldPerformDownload: true,
                isAppInitiated: false,
                navigationType: .other,
                isAppInitiatedRedirect: true
            ),
            .allow
        )
        XCTAssertEqual(
            BrowserNavigationDecision.classify(
                url: fileURL,
                hasTargetFrame: true,
                shouldPerformDownload: false,
                isAppInitiated: false,
                navigationType: .other,
                isAppInitiatedRedirect: true
            ),
            .blockScheme
        )
    }

    @MainActor
    func testStaleNavigationFailureDoesNotClearNewerRedirectState() throws {
        let webView = WKWebView(frame: .init(x: 0, y: 0, width: 320, height: 240))
        let engine = BrowserWebKitPageEngine(webView: webView)
        let firstURL = try XCTUnwrap(URL(string: "https://example.com/"))
        let secondURL = try XCTUnwrap(URL(string: "https://youtube.com/"))
        let secondWWW = try XCTUnwrap(URL(string: "https://www.youtube.com/"))

        let staleNav = try XCTUnwrap(webView.loadHTMLString("<title>One</title>", baseURL: nil))
        engine.recordAppInitiatedWebNavigation(firstURL)
        engine.bindAppInitiatedNavigation(staleNav)

        // Newer navigation recorded before its WKNavigation is bound.
        engine.recordAppInitiatedWebNavigation(secondURL)
        engine.clearAppInitiatedRedirect(for: staleNav)
        XCTAssertTrue(engine.matchesAppInitiatedRedirect(secondWWW))

        // Newer navigation bound; stale failure still must not clear it.
        let newerNav = try XCTUnwrap(webView.loadHTMLString("<title>Two</title>", baseURL: nil))
        engine.bindAppInitiatedNavigation(newerNav)
        engine.clearAppInitiatedRedirect(for: staleNav)
        XCTAssertTrue(engine.matchesAppInitiatedRedirect(secondWWW))

        // Failure matching the newer navigation clears its redirect state.
        engine.clearAppInitiatedRedirect(for: newerNav)
        XCTAssertFalse(engine.matchesAppInitiatedRedirect(secondWWW))
    }

    @MainActor
    func testNavigationHistoryDocumentDidCommitPreservesRetainedEntriesAndIdentities() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ohm-nav-history-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let firstURL = directory.appendingPathComponent("one.html")
        let secondURL = directory.appendingPathComponent("two.html")
        try Data("<title>One</title>".utf8).write(to: firstURL)
        try Data("<title>Two</title>".utf8).write(to: secondURL)

        let webView = WKWebView(frame: .init(x: 0, y: 0, width: 320, height: 240))
        let waiter = NavigationCommitWaiter()
        webView.navigationDelegate = waiter

        webView.loadFileURL(firstURL, allowingReadAccessTo: directory)
        try await waiter.waitForFinish()
        var history = BrowserPageNavigationHistory()
        history.synchronize(with: webView.backForwardList)
        let firstItem = try XCTUnwrap(webView.backForwardList.currentItem)
        let firstEntryID = try XCTUnwrap(history.reported?.entries.first?.id)
        history.recordLink(to: secondURL, in: webView.backForwardList)

        webView.loadFileURL(secondURL, allowingReadAccessTo: directory)
        try await waiter.waitForFinish()
        history.documentDidCommit(in: webView.backForwardList)

        XCTAssertTrue(history.backItems.contains { $0 === firstItem })
        XCTAssertTrue(history.item(firstEntryID) === firstItem)
        XCTAssertEqual(history.reported?.entries.first?.id, firstEntryID)
    }

    func testMainFrameHTMLResponseDisplaysUnlessServerRequestsAttachment() throws {
        let youtubeURL = try XCTUnwrap(URL(string: "https://www.youtube.com/"))
        let htmlResponse = try XCTUnwrap(
            HTTPURLResponse(
                url: youtubeURL,
                statusCode: 200,
                httpVersion: "HTTP/2",
                headerFields: ["Content-Type": "text/html; charset=utf-8"]
            )
        )
        let xhtmlResponse = try XCTUnwrap(
            HTTPURLResponse(
                url: youtubeURL,
                statusCode: 200,
                httpVersion: "HTTP/2",
                headerFields: ["Content-Type": "application/xhtml+xml; charset=utf-8"]
            )
        )
        let attachmentResponse = try XCTUnwrap(
            HTTPURLResponse(
                url: youtubeURL,
                statusCode: 200,
                httpVersion: "HTTP/2",
                headerFields: [
                    "Content-Type": "text/html; charset=utf-8",
                    "Content-Disposition": "attachment; filename=\"www.youtube.com.html\"",
                ]
            )
        )
        let binaryResponse = try XCTUnwrap(
            HTTPURLResponse(
                url: try XCTUnwrap(URL(string: "https://example.com/archive.bin")),
                statusCode: 200,
                httpVersion: "HTTP/2",
                headerFields: ["Content-Type": "application/octet-stream"]
            )
        )

        XCTAssertEqual(
            BrowserNavigationResponseIntent.classify(
                canShowMIMEType: false,
                response: htmlResponse,
                isForMainFrame: true
            ),
            .display
        )
        XCTAssertEqual(
            BrowserNavigationResponseIntent.classify(
                canShowMIMEType: false,
                response: xhtmlResponse,
                isForMainFrame: true
            ),
            .display
        )
        XCTAssertEqual(
            BrowserNavigationResponseIntent.classify(
                canShowMIMEType: false,
                response: attachmentResponse,
                isForMainFrame: true
            ),
            .download
        )
        XCTAssertEqual(
            BrowserNavigationResponseIntent.classify(
                canShowMIMEType: false,
                response: binaryResponse,
                isForMainFrame: true
            ),
            .download
        )
        XCTAssertEqual(
            BrowserNavigationResponseIntent.classify(
                canShowMIMEType: false,
                response: htmlResponse,
                isForMainFrame: false
            ),
            .download
        )
    }
}

@MainActor
final class BrowserExternalSchemeCoordinatorTests: XCTestCase {
    func testUserInitiatedHandOffPromptsOnceThenRemembersTheApproval() async throws {
        let harness = Harness(response: .openAndRemember)
        let mailURL = try XCTUnwrap(URL(string: "mailto:person@example.com"))

        await harness.coordinator.resolve(
            destinationURL: mailURL,
            trigger: .explicitUserNavigation,
            origin: harness.origin
        )

        XCTAssertEqual(harness.opened, [mailURL])
        XCTAssertEqual(harness.promptCount, 1)
        XCTAssertEqual(
            harness.permissionCenter.decision(
                for: .externalApplications,
                origin: harness.origin,
                detail: "mailto",
                in: harness.spaceID
            ),
            .grantPersistently
        )

        await harness.coordinator.resolve(
            destinationURL: mailURL,
            trigger: .explicitUserNavigation,
            origin: harness.origin
        )

        XCTAssertEqual(harness.opened, [mailURL, mailURL])
        XCTAssertEqual(harness.promptCount, 1, "A remembered approval must skip the prompt.")
    }

    func testScriptedHandOffOpensWhenTheOriginAlreadyApprovedThatScheme() async throws {
        let harness = Harness(response: .cancel)
        let meetingURL = try XCTUnwrap(URL(string: "zoommtg://zoom.us/join?confno=1"))
        let mailURL = try XCTUnwrap(URL(string: "mailto:person@example.com"))
        harness.permissionCenter.setDecision(
            .grantPersistently,
            for: .externalApplications,
            origin: harness.origin,
            detail: "zoommtg",
            in: harness.spaceID
        )

        await harness.coordinator.resolve(
            destinationURL: meetingURL,
            trigger: .scripted,
            origin: harness.origin
        )
        await harness.coordinator.resolve(
            destinationURL: mailURL,
            trigger: .scripted,
            origin: harness.origin
        )

        XCTAssertEqual(
            harness.opened,
            [meetingURL],
            "Approving one scheme must not approve every other scheme."
        )
        XCTAssertEqual(harness.handOffs, 1, "A declined link leaves its page be.")
        XCTAssertEqual(
            harness.promptCount,
            1,
            "An unapproved scheme from the same origin must still ask."
        )
    }

    @MainActor
    private final class Harness {
        let spaceID = UUID()
        let origin = SiteOrigin(scheme: "https", host: "mail.example", port: 443)
        let permissionCenter = BrowserSitePermissionCenter()
        let coordinator: BrowserExternalSchemeCoordinator
        private(set) var opened: [URL] = []
        private(set) var promptCount = 0
        private(set) var handOffs = 0

        init(response: BrowserExternalSchemePromptResponse) {
            var recordOpen: (URL) -> Void = { _ in }
            var recordPrompt: () -> Void = {}
            coordinator = BrowserExternalSchemeCoordinator(
                spaceID: spaceID,
                spaceName: "Work",
                permissionCenter: permissionCenter,
                prompt: { _, _, _ in
                    recordPrompt()
                    return response
                },
                opensExternalURL: { recordOpen($0) }
            )
            recordOpen = { [weak self] url in self?.opened.append(url) }
            recordPrompt = { [weak self] in self?.promptCount += 1 }
            coordinator.handedOff = { [weak self] in self?.handOffs += 1 }
        }
    }
}

@MainActor
final class BrowserPopupSchemeRoutingTests: XCTestCase {

    func testABlockedSchemePopupIsDroppedWithoutAHandOffOrAPage() throws {
        for address in ["javascript:alert(1)", "file:///etc/passwd"] {
            let harness = Harness()

            let webView = harness.resolveOpen(
                url: try XCTUnwrap(URL(string: address)),
                navigationType: .linkActivated,
                currentURL: try XCTUnwrap(URL(string: "https://hostile.example/"))
            )

            XCTAssertNil(webView)
            XCTAssertTrue(harness.handedOff.isEmpty, "\(address) must not launch another app.")
            XCTAssertTrue(harness.offeredURLs.isEmpty)
        }
    }

    @MainActor
    private final class Harness {
        struct HandOff: Equatable {
            let url: URL
            let trigger: BrowserPopupTrigger
            let origin: SiteOrigin?
        }

        let coordinator: BrowserPopupCoordinator
        private(set) var handedOff: [HandOff] = []
        private(set) var offeredURLs: [URL?] = []

        init() {
            var recordHandOff: (HandOff) -> Void = { _ in }
            coordinator = BrowserPopupCoordinator(
                handOffExternalScheme: { url, trigger, origin in
                    recordHandOff(HandOff(url: url, trigger: trigger, origin: origin))
                }
            )
            recordHandOff = { [weak self] handOff in self?.handedOff.append(handOff) }
        }

        func resolveOpen(
            url: URL?,
            navigationType: WKNavigationType,
            currentURL: URL?
        ) -> WKWebView? {
            coordinator.resolveOpen(
                for: StubNewWindowNavigationAction(
                    url: url,
                    navigationType: navigationType
                ),
                currentURL: currentURL
            ) { requestedURL in
                self.offeredURLs.append(requestedURL)
                return nil
            }
        }
    }
}

/// WebKit never lets an app build a real `WKNavigationAction`, so this stands in
/// for the one handed to `createWebViewWith`: no target frame, and a navigation
/// type that selects the popup trigger under test. It deliberately has no source
/// frame, which is how the coordinator's fallback to the visible page is covered.
private final class StubNewWindowNavigationAction: WKNavigationAction,
    BrowserNavigationActionSourceOriginProviding
{
    private let stubRequest: URLRequest
    private let stubNavigationType: WKNavigationType

    init(url: URL?, navigationType: WKNavigationType) {
        var request = URLRequest(url: URL(fileURLWithPath: "/"))
        request.url = url
        stubRequest = request
        stubNavigationType = navigationType
        super.init()
    }

    override var request: URLRequest { stubRequest }
    override var navigationType: WKNavigationType { stubNavigationType }
    override var targetFrame: WKFrameInfo? { nil }
    var browserSourceOrigin: SiteOrigin? { nil }
}

@MainActor
private final class NavigationCommitWaiter: NSObject, WKNavigationDelegate {
    private var continuation: CheckedContinuation<Void, Error>?

    func waitForFinish() async throws {
        try await withCheckedThrowingContinuation { continuation = $0 }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        continuation?.resume()
        continuation = nil
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        continuation?.resume(throwing: error)
        continuation = nil
    }

    func webView(
        _ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error
    ) {
        continuation?.resume(throwing: error)
        continuation = nil
    }
}
