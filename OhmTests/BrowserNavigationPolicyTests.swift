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
                shouldPerformDownload: true
            ),
            .handOffToSystem(mailURL)
        )
        XCTAssertEqual(
            BrowserNavigationDecision.classify(
                url: try XCTUnwrap(URL(string: "javascript:alert(1)")),
                shouldPerformDownload: false
            ),
            .blockScheme
        )
        XCTAssertEqual(
            BrowserNavigationDecision.classify(
                url: try XCTUnwrap(URL(string: "https://example.com/next")),
                shouldPerformDownload: false
            ),
            .allow
        )
    }

    /// WebKit marks a link with a `download` attribute, and only as an
    /// activated link, so nothing else that carries the mark may save a page:
    /// not a typed address, a redirect to another site, a reload or a return
    /// through history.
    func testOnlyAnActivatedDownloadLinkDownloads() throws {
        let page = try XCTUnwrap(URL(string: "https://www.youtube.com/"))
        for isAppInitiated in [true, false] {
            for navigationType in [WKNavigationType.other, .reload, .backForward, .formSubmitted, .formResubmitted] {
                XCTAssertEqual(
                    BrowserNavigationDecision.classify(
                        url: page, shouldPerformDownload: true,
                        isAppInitiated: isAppInitiated, navigationType: navigationType),
                    .allow, "type \(navigationType.rawValue), app-initiated \(isAppInitiated)")
            }
            XCTAssertEqual(
                BrowserNavigationDecision.classify(
                    url: page, shouldPerformDownload: true,
                    isAppInitiated: isAppInitiated, navigationType: .linkActivated),
                .download)
        }
        XCTAssertEqual(
            BrowserNavigationDecision.classify(
                url: URL(fileURLWithPath: "/tmp/ohm-download-fixture.html"),
                shouldPerformDownload: true, navigationType: .linkActivated),
            .blockScheme, "A web page's link to a local file stays blocked.")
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

    func testPagesAndEmptyResponsesDisplayInEveryFrameUnlessServerSendsAnAttachment() throws {
        for isForMainFrame in [true, false] {
            for type in ["text/html; charset=utf-8", "TEXT/HTML", "application/xhtml+xml"] {
                XCTAssertEqual(
                    try intent(["Content-Type": type], isForMainFrame: isForMainFrame), .display, type)
                XCTAssertEqual(
                    try intent(
                        ["Content-Type": type, "Content-Disposition": "inline; filename=\"page.html\""],
                        isForMainFrame: isForMainFrame),
                    .display, type)
                XCTAssertEqual(
                    try intent(
                        ["Content-Type": type, "Content-Disposition": "Attachment; filename=\"page.html\""],
                        isForMainFrame: isForMainFrame),
                    .download, type)
            }
            for status in [204, 205, 304] {
                XCTAssertEqual(
                    try intent(
                        ["Content-Type": "application/octet-stream"], status: status, isForMainFrame: isForMainFrame),
                    .display, "status \(status)")
            }
        }
    }

    func testFilesDownloadFromEitherFrameButAnEmbedMustSayItIsOne() throws {
        for isForMainFrame in [true, false] {
            for (path, type) in [
                ("/archive.zip", "application/zip"), ("/Ohm.dmg", "application/x-apple-diskimage"),
                ("/archive.bin", "application/octet-stream"),
            ] {
                XCTAssertEqual(
                    try intent(["Content-Type": type], path: path, isForMainFrame: isForMainFrame), .download, path)
            }
            XCTAssertEqual(
                try intent(
                    ["Content-Type": "application/pdf", "Content-Disposition": "attachment"], path: "/report.pdf",
                    canShowMIMEType: true, isForMainFrame: isForMainFrame),
                .download)
        }
        // WebKit calls both of these binary: a beacon that names no type, and
        // a page its server mislabels.
        XCTAssertEqual(try intent([:], path: "/beacon", isForMainFrame: false), .display)
        XCTAssertEqual(
            try intent(["Content-Type": "application/octet-stream"], path: "/index.html", isForMainFrame: false),
            .display)
        XCTAssertEqual(try intent([:], path: "/firmware", isForMainFrame: true), .download)
        // WebKit gives a response without an HTTP status as a plain one, which
        // is no file from the web, unlike one a script made.
        for (address, expected) in [
            ("https://www.youtube.com/", BrowserNavigationResponseIntent.display),
            ("blob:https://www.youtube.com/1", .download),
        ] {
            let response = URLResponse(
                url: try XCTUnwrap(URL(string: address)), mimeType: nil, expectedContentLength: -1,
                textEncodingName: nil)
            XCTAssertEqual(
                BrowserNavigationResponseIntent.classify(canShowMIMEType: false, response: response), expected, address)
        }
    }

    func testHTTPErrorsAndZeroByteResponsesDoNotAutoDownload() throws {
        for isForMainFrame in [true, false] {
            for status in [403, 405, 429, 500, 999] {
                XCTAssertEqual(
                    try intent(
                        ["Content-Length": "0"], path: "/in/person", status: status, isForMainFrame: isForMainFrame),
                    .display, "status \(status) empty")
                XCTAssertEqual(
                    try intent(
                        ["Content-Type": "application/octet-stream"], path: "/in/person", status: status,
                        isForMainFrame: isForMainFrame),
                    .display, "status \(status) binary")
            }
            XCTAssertEqual(
                try intent(["Content-Length": "0"], path: "/in/person", status: 200, isForMainFrame: isForMainFrame),
                .display, "200 empty without attachment")
            XCTAssertEqual(
                try intent(
                    ["Content-Length": "0", "Content-Disposition": "attachment; filename=\"empty.txt\""],
                    path: "/empty.txt", status: 200, isForMainFrame: isForMainFrame),
                .download, "explicit 200 attachment still downloads")
            XCTAssertEqual(
                try intent(
                    ["Content-Length": "0", "Content-Disposition": "attachment; filename=\"err\""],
                    path: "/in/person", status: 999, isForMainFrame: isForMainFrame),
                .display, "empty HTTP error does not download even with attachment header")
        }
    }

    /// A link taken for a file by its address, such as a wiki's page about a
    /// picture, opens the page that answers and leaves no download behind.
    @MainActor
    func testAGuessedFileOpensThePageThatAnswersAndStillSavesAFile() async throws {
        let server = try BrowserPrivacyHTTPServer()
        server.overrideResponse = { request in
            let type = request.path.hasSuffix(".jpg") ? "text/html" : "application/pdf"
            return ("200 OK", "Content-Type: \(type)\r\n", Data("body".utf8))
        }
        try await server.start()
        defer { server.stop() }
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        let page = WebKitEnginePage(
            id: UUID(), profileID: UUID(), webView: WKWebView(frame: .zero, configuration: configuration),
            contentRuleLists: [], isPrivate: true)
        let binding = WebKitEngineBinding(keepsProfilesInMemory: true)
        let downloads = binding.downloads

        for (path, isPage) in [("/wiki/File:Example.jpg", true), ("/report.pdf", false)] {
            var opened = 0
            let request = URLRequest(url: server.url(host: "127.0.0.1", path: path))
            page.webView.startDownload(using: request) { download in
                downloads.start(download, from: page, isUserInitiated: true, openPage: { opened += 1 })
            }
            let deadline = ContinuousClock.now + .seconds(5)
            while opened == 0, downloads.destinationIDs.isEmpty, ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(10))
            }
            XCTAssertEqual(opened, isPage ? 1 : 0, path)
            XCTAssertEqual(downloads.destinationIDs.isEmpty, isPage, path)
            XCTAssertEqual(downloads.activeIDs.isEmpty, isPage, path)
        }
        for id in downloads.activeIDs { downloads.remove(id) }
    }

    private func intent(
        _ headers: [String: String], path: String = "/", status: Int = 200, canShowMIMEType: Bool = false,
        isForMainFrame: Bool
    ) throws -> BrowserNavigationResponseIntent {
        let url = try XCTUnwrap(URL(string: "https://www.youtube.com\(path)"))
        return BrowserNavigationResponseIntent.classify(
            canShowMIMEType: canShowMIMEType,
            response: try XCTUnwrap(
                HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/2", headerFields: headers)),
            isForMainFrame: isForMainFrame)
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

    func testExternalPopupSeeksConsentWithTheOpenerOriginWithoutOfferingAPage() throws {
        let harness = Harness()
        let mail = try XCTUnwrap(URL(string: "mailto:person@example.com"))
        let opener = try XCTUnwrap(URL(string: "https://mail.example/inbox"))

        XCTAssertNil(harness.resolveOpen(url: mail, navigationType: .linkActivated, currentURL: opener))
        XCTAssertEqual(
            harness.handedOff,
            [.init(url: mail, trigger: .explicitUserNavigation, origin: SiteOrigin(url: opener))])
        XCTAssertTrue(harness.offeredURLs.isEmpty)
    }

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
