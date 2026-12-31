import Foundation
import Network
import OhmCore
import OhmDeviceLink
import UIKit
import WebKit
import XCTest

@testable import OhmMobile

@MainActor
final class MobileBrowserInteropTests: XCTestCase {

    func testWebsiteModeReloadsAndAppliesToTheNextNavigation() async throws {
        try await withWebsitePage { page, baseURL in
            let webView = page.webView
            let url = baseURL.appendingPathComponent("page")
            let idiom = UIDevice.current.userInterfaceIdiom

            @MainActor func checkDocument(desktop: Bool) async throws {
                let agent = try await webView.evaluateJavaScript("navigator.userAgent") as? String
                let platform = try await webView.evaluateJavaScript("navigator.platform") as? String
                XCTAssertEqual(platform, desktop ? "MacIntel" : idiom == .pad ? "iPad" : "iPhone")
                XCTAssertEqual(
                    agent, BrowserPlatformUserAgent.customUserAgent(for: desktop ? .desktop : .mobile, idiom: idiom))
            }

            XCTAssertEqual(webView.configuration.defaultWebpagePreferences.preferredContentMode, .recommended)
            let first = try XCTUnwrap(webView.load(URLRequest(url: url)))
            try await waitUntil(timeout: 10) { page.completedNavigationCount > 0 }
            // WebKit can report its unset override as an empty string.
            XCTAssertTrue(webView.customUserAgent?.isEmpty ?? true)
            XCTAssertEqual(page.websiteMode, .recommended)
            let defaultDesktop = first.effectiveContentMode == .desktop
            XCTAssertEqual(page.showsDesktopWebsite, defaultDesktop)
            for desktop in [!defaultDesktop, defaultDesktop] {
                let completed = page.completedNavigationCount
                page.toggleWebsiteMode()
                try await waitUntil(timeout: 10) { page.completedNavigationCount > completed }
                try await checkDocument(desktop: desktop)
                let navigation = try XCTUnwrap(webView.load(URLRequest(url: url)))
                try await waitUntil(timeout: 10) { page.completedNavigationCount > completed + 1 }
                XCTAssertEqual(navigation.effectiveContentMode, desktop ? .desktop : .mobile)
                try await checkDocument(desktop: desktop)
            }
        }
    }

    func testWebsiteModeRetriesRedirectedGETButNeverReplaysFormDestination() async throws {
        try await withWebsitePage { page, baseURL in
            let webView = page.webView
            let site = baseURL.appendingPathComponent("site")
            page.websiteMode = .mobile
            webView.load(URLRequest(url: site))
            try await waitUntil(timeout: 10) { page.completedNavigationCount > 0 }
            XCTAssertEqual(webView.url?.path, "/page")
            page.toggleWebsiteMode()
            try await waitUntil(timeout: 10) { page.completedNavigationCount > 1 }
            XCTAssertEqual(webView.url, site)

            var form = URLRequest(url: baseURL.appendingPathComponent("form"))
            form.httpMethod = "POST"
            form.httpBody = Data("name=test".utf8)
            webView.load(form)
            try await waitUntil(timeout: 10) { page.completedNavigationCount > 2 }
            XCTAssertEqual(webView.url?.path, "/page")
            page.toggleWebsiteMode()
            try await waitUntil(timeout: 10) { page.completedNavigationCount > 3 }
            XCTAssertEqual(webView.url?.path, "/page")
        }
    }

    func testPopupInheritsExplicitWebsiteMode() async throws {
        try await withWebsitePage { page, baseURL in
            let pages = try XCTUnwrap(page.host)
            let browser = pages.browser
            let webView = page.webView
            page.websiteMode = .desktop
            webView.load(URLRequest(url: baseURL.appendingPathComponent("page")))
            try await waitUntil(timeout: 10) { page.completedNavigationCount > 0 }
            webView.configuration.preferences.javaScriptCanOpenWindowsAutomatically = true
            let opened = try await webView.evaluateJavaScript("window.open('/page') !== null") as? Bool
            XCTAssertEqual(opened, true)
            let popup = try XCTUnwrap(
                browser.shownSpace?.tabs.models.first { $0.id != page.tabID }.flatMap {
                    pages.residentPage(ofTab: $0.id)
                })
            try await waitUntil(timeout: 10) { popup.completedNavigationCount > 0 }
            XCTAssertEqual(popup.websiteMode, .desktop)
            XCTAssertEqual(popup.webView.customUserAgent, webView.customUserAgent)
            XCTAssertEqual(popup.effectiveContentMode, .desktop)
        }
    }

    func testPrivateDisguisedExecutableDownloadWaitsForItsSpaceAndCancellationWritesNothing() async throws {
        let filename = "ohm-private-\(UUID().uuidString).jpg"
        let server = try MobileDownloadHTTPServer(
            payload: Data("potentially dangerous private download".utf8),
            filename: filename,
            mimeType: "application/x-mach-binary"
        )
        let port = try await server.start()
        let sourceURL = try XCTUnwrap(URL(string: "http://localhost:\(port)/\(filename)"))
        let destination = URL.documentsDirectory
            .appendingPathComponent("Downloads", isDirectory: true)
            .appendingPathComponent(filename)
        let browser = BrowserStore.privateBrowsing(core: .hostingPages())
        let permissionCenter = BrowserSitePermissionCenter(core: browser.core)
        let pages = MobileBrowserPageStore(
            browser: browser,
            workspaceKind: .private,
            permissionCenter: permissionCenter
        )
        let privateSpace = try XCTUnwrap(browser.shownSpace)
        let sourceOrigin = try XCTUnwrap(SiteOrigin(url: sourceURL))
        permissionCenter.setDecision(
            .grantForSession,
            for: .automaticDownloads,
            origin: sourceOrigin,
            in: privateSpace.id
        )
        pages.select()
        let page = try XCTUnwrap(pages.activePage)
        defer {
            server.stop()
            try? FileManager.default.removeItem(at: destination)
            pages.downloadRiskConfirmation.cancelAll(profileIDs: [privateSpace.profileID])
            pages.closePrivateBrowsingSession(browser.spaceModels.map(BrowserSpaceRuntimeAssignment.init(space:)))
        }

        // User initiation bypasses the extra prompt for ordinary installers.
        // An executable disguised as an image still requires confirmation.
        page.webView.startDownload(using: URLRequest(url: sourceURL)) { download in
            page.webKitPage.startDownload(download, isUserInitiated: true)
        }

        try await waitUntil(timeout: 5) {
            pages.downloadRiskConfirmation.request != nil
        }
        let request = try XCTUnwrap(pages.downloadRiskConfirmation.request)
        XCTAssertEqual(request.assessment.sanitizedFilename, filename)
        XCTAssertTrue(request.assessment.reasons.contains(.dangerousTypeMismatch))
        XCTAssertEqual(request.spaceName, "Private")
        XCTAssertEqual(request.sourceHost, "localhost")
        XCTAssertEqual(pages.downloadCenter.items.first?.phase, .awaitingApproval)
        XCTAssertEqual(
            pages.downloadCenter.items.first?.profileID,
            privateSpace.profileID
        )

        pages.downloadRiskConfirmation.cancel()

        try await waitUntil(timeout: 5) {
            pages.downloadCenter.items.contains {
                if case .canceled = $0.phase { return true }
                return false
            }
        }
        XCTAssertEqual(pages.downloadCenter.items.first?.phase, .canceled)
        XCTAssertEqual(
            pages.downloadCenter.items.first?.message,
            "Canceled before downloading a potentially dangerous file."
        )
        XCTAssertNil(pages.downloadCenter.items.first?.destinationURL)
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
    }

    func testADownloadFromAnotherSiteFollowsThePagesAutomaticDownloadChoice() async throws {
        let filename = "ohm-cdn-\(UUID().uuidString).payload"
        let server = try MobileDownloadHTTPServer(
            payload: Data("download served by another site".utf8),
            filename: filename,
            pageHTML: "<!doctype html><title>Release</title>"
        )
        let port = try await server.start()
        let pageURL = try XCTUnwrap(URL(string: "http://localhost:\(port)/page"))
        // The file comes from another site, as a release page's files come
        // from its CDN.
        let fileURL = try XCTUnwrap(URL(string: "http://127.0.0.1:\(port)/\(filename)"))
        let profileID = UUID()
        let tab = TabState.Seed(title: "Release", url: nil, placement: .current)
        let space = SpaceState.Seed(
            profileID: profileID,
            name: "Download Space",
            symbol: "arrow.down.circle",
            accent: .teal,
            folders: [],
            tabs: [tab]
        )
        let browser = BrowserStore.hostingPages(SessionState.Seed(spaces: [space]))
        let permissionCenter = BrowserSitePermissionCenter(core: browser.core)
        let downloads = MobileBrowserDownloads(core: browser.core, permissionCenter: permissionCenter)
        let page = try XCTUnwrap(
            browser.openWebKitPage(in: space.id, for: tab.id).map { opened in
                MobileBrowserPage(
                    corePage: opened.core,
                    webKitPage: opened.webKit,
                    tab: browser.pageTab(tab.id, in: space.id),
                    space: browser.hostedSpace(space.id),
                    downloadCenter: downloads.center,
                    permissionCenter: permissionCenter
                )
            }
        )
        permissionCenter.setDecision(
            .denyPersistently,
            for: .automaticDownloads,
            origin: try XCTUnwrap(SiteOrigin(url: pageURL)),
            in: space.id
        )
        defer { server.stop() }

        page.webView.load(URLRequest(url: pageURL))
        try await waitUntil(timeout: 5) {
            page.webView.backForwardList.currentItem?.url == pageURL && !page.webView.isLoading
        }
        // While this navigation becomes a download, the web view's URL is
        // already the file's; the page's site still owns the choice.
        page.webView.load(URLRequest(url: fileURL))

        // In the Simulator WebKit takes four to five seconds to hand a
        // navigation to another site over as a download.
        let center = downloads.center
        try await waitUntil(timeout: 15) {
            center.items.contains { $0.phase != .preparing }
        }
        XCTAssertEqual(center.items.first?.phase, .blockedAutomaticDownload)
        await Self.removeDataStore(profileID)
    }

    private func withWebsitePage(_ body: @MainActor (MobileBrowserPage, URL) async throws -> Void) async throws {
        let server = try MobileDownloadHTTPServer(payload: Data(), filename: "unused", pageHTML: "<title>Mode</title>")
        let port = try await server.start()
        defer { server.stop() }
        let baseURL = try XCTUnwrap(URL(string: "http://localhost:\(port)"))
        let browser = BrowserStore.privateBrowsing(core: .hostingPages())
        let pages = MobileBrowserPageStore(browser: browser, workspaceKind: .private)
        defer { pages.closePrivateBrowsingSession(browser.spaceModels.map(BrowserSpaceRuntimeAssignment.init(space:))) }
        pages.select()
        let page = try XCTUnwrap(pages.activePage)
        try await body(page, baseURL)
    }

    private func waitUntil(
        timeout: TimeInterval,
        condition: @escaping @MainActor () async throws -> Bool
    ) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while try await !condition() {
            if Date() >= deadline {
                throw MobileBrowserInteropTestError.timedOut
            }
            try await Task.sleep(for: .milliseconds(25))
        }
    }

    private static func removeDataStore(_ identifier: UUID) async {
        await withCheckedContinuation { continuation in
            WKWebsiteDataStore.remove(forIdentifier: identifier) { _ in continuation.resume() }
        }
    }

    // MARK: - Link context menu Super Copy

    func testSuperCopyLinkActionsSanitizeCopyAndShareAndDropReadingList() throws {
        let rawURL = try XCTUnwrap(URL(string: "https://example.com/article?utm_source=x&id=7"))
        let cleanedLink = OhmKernel.hostingPages().linkToCopy(rawURL)
        let expectedURL = try XCTUnwrap(cleanedLink.url)
        XCTAssertEqual(expectedURL.absoluteString, "https://example.com/article?id=7")

        let copyAction = UIAction(
            title: "Copy Link",
            identifier: MobileBrowserPage.webKitCopyActionIdentifier
        ) { _ in XCTFail("WebKit copy handler must not run") }
        let shareAction = UIAction(
            title: "Share…",
            identifier: MobileBrowserPage.webKitShareActionIdentifier
        ) { _ in XCTFail("WebKit share handler must not run") }
        let readingListAction = UIAction(
            title: "Add to Reading List",
            identifier: MobileBrowserPage.webKitAddToReadingListActionIdentifier
        ) { _ in XCTFail("WebKit reading list handler must not run") }
        let openAction = UIAction(
            title: "Open",
            identifier: UIAction.Identifier("WKElementActionTypeOpen")
        ) { _ in }

        let nestedMenu = UIMenu(title: "Link Actions", children: [copyAction, shareAction, readingListAction])
        let readingListOnlyMenu = UIMenu(title: "Safari", children: [readingListAction])
        let suggested: [UIMenuElement] = [openAction, nestedMenu, readingListOnlyMenu]

        var copiedLink: BrowserCopiedLink?
        var sharedURL: URL?
        let filtered = MobileBrowserPage.superCopyLinkActions(
            suggested,
            link: cleanedLink,
            onCopy: { copiedLink = $0 },
            onShare: { sharedURL = $0 }
        )

        XCTAssertEqual(filtered.count, 2)
        let preservedOpen = try XCTUnwrap(filtered[0] as? UIAction)
        XCTAssertEqual(preservedOpen.identifier, UIAction.Identifier("WKElementActionTypeOpen"))

        let filteredSubmenu = try XCTUnwrap(filtered[1] as? UIMenu)
        XCTAssertEqual(filteredSubmenu.children.count, 2)

        let replacedCopy = try XCTUnwrap(filteredSubmenu.children[0] as? UIAction)
        XCTAssertEqual(replacedCopy.identifier, MobileBrowserPage.webKitCopyActionIdentifier)
        replacedCopy.performWithSender(nil, target: nil)
        XCTAssertEqual(copiedLink?.url, expectedURL)

        let replacedShare = try XCTUnwrap(filteredSubmenu.children[1] as? UIAction)
        XCTAssertEqual(replacedShare.identifier, MobileBrowserPage.webKitShareActionIdentifier)
        replacedShare.performWithSender(nil, target: nil)
        XCTAssertEqual(sharedURL, expectedURL)

        let failClosed = MobileBrowserPage.superCopyLinkActions(
            suggested,
            link: nil,
            onCopy: { _ in XCTFail("Copy must be dropped when link URL is nil") },
            onShare: { _ in XCTFail("Share must be dropped when link URL is nil") }
        )
        XCTAssertEqual(failClosed.count, 1)
        let onlyOpen = try XCTUnwrap(failClosed[0] as? UIAction)
        XCTAssertEqual(onlyOpen.identifier, UIAction.Identifier("WKElementActionTypeOpen"))

        let saveImage = UIAction(
            title: "Save to Photos", identifier: UIAction.Identifier("WKElementActionTypeSaveImage")
        ) { _ in }
        let copyImage = UIAction(
            title: "Copy Image", identifier: UIAction.Identifier("WKElementActionTypeCopyImage")
        ) { _ in }
        let imageActions = MobileBrowserPage.superCopyLinkActions(
            [copyAction, shareAction, saveImage, copyImage],
            link: nil,
            onCopy: { _ in XCTFail("Copy link must be dropped when link URL is nil") },
            onShare: { _ in XCTFail("Share link must be dropped when link URL is nil") }
        )
        XCTAssertEqual(
            imageActions.compactMap { ($0 as? UIAction)?.identifier },
            [
                UIAction.Identifier("WKElementActionTypeSaveImage"),
                UIAction.Identifier("WKElementActionTypeCopyImage"),
            ]
        )
    }

    func testAskWebLinkMenuUsesSuperCopy() throws {
        let core = OhmKernel.hostingPages()
        let rawURL = try XCTUnwrap(URL(string: "https://example.com/article?utm_source=x&id=7"))
        let cleanedLink = core.linkToCopy(rawURL)
        let expectedURL = try XCTUnwrap(cleanedLink.url)
        XCTAssertEqual(expectedURL.absoluteString, "https://example.com/article?id=7")

        var openedURL: URL?
        var copiedLink: BrowserCopiedLink?
        var sharedURL: URL?
        let menu = OrbitAskTextView.webLinkMenu(
            for: rawURL,
            copied: cleanedLink,
            onOpen: { openedURL = $0 },
            onCopy: { copiedLink = $0 },
            onShare: { sharedURL = $0 }
        )
        XCTAssertEqual(menu.children.count, 3)
        for child in menu.children {
            (child as? UIAction)?.performWithSender(nil, target: nil)
        }
        XCTAssertEqual(openedURL, rawURL)
        XCTAssertEqual(copiedLink?.url, expectedURL)
        XCTAssertEqual(sharedURL, expectedURL)

        let failClosedMenu = OrbitAskTextView.webLinkMenu(
            for: rawURL,
            copied: nil,
            onOpen: { openedURL = $0 },
            onCopy: { _ in XCTFail("Copy must be omitted when link preparation fails") },
            onShare: { _ in XCTFail("Share must be omitted when link preparation fails") }
        )
        XCTAssertEqual(failClosedMenu.children.count, 1)
    }

    func testAMacsChatIsReadAgainAfterItsSavedFileOrItsMacFails() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let mac = UUID()
        let chat = BrowserAskThread(
            id: UUID(), title: "Chat", hostDeviceID: mac, remoteSessionID: UUID(),
            turns: [BrowserAskTurn(id: UUID(), prompt: String(repeating: "Long ", count: 60), reply: "Saved")])
        let remote = MobileRemoteTurnsBackend()
        func makeStore() -> AskSessionStore {
            let bridge = OhmDeviceLinkBridge(archive: .init(url: folder.appending(path: "paired.json")))
            let identity = DeviceIdentity(name: "Mac", kind: .macDesktop)
            bridge.remember(
                LinkedDevice(
                    id: mac, name: identity.name, kind: identity.kind, publicKeyFingerprint: identity.fingerprint,
                    publicKeyData: identity.publicKeyData, grantedScope: .approve))
            return AskSessionStore(
                local: nil, remote: remote, deviceLink: DeviceLinkSessionStore(bridge: bridge, hosting: nil),
                archive: OhmLocalArchive(url: folder.appending(path: "threads.json")))
        }
        OhmLocalArchive<[BrowserAskThread]>(url: folder.appending(path: "threads.json")).write([chat])
        let file = makeStore().threadArchive(for: chat.id)
        XCTAssertEqual(file.read()?.turns.map(\.prompt), chat.turns.map(\.prompt))
        try Data("unreadable".utf8).write(to: file.url)

        let store = makeStore()
        let failed = await store.loadTurns(of: chat.id)
        XCTAssertEqual(failed, .failed)
        XCTAssertEqual(store.threadMetadata(chat.id)?.isCold, true)

        remote.turns = chat.turns
        let loaded = await store.loadTurns(of: chat.id)
        XCTAssertEqual(loaded, .loaded)
        XCTAssertEqual(store.threadMetadata(chat.id)?.isCold, false)
        XCTAssertEqual(store.thread(chat.id)?.turns.map(\.prompt), chat.turns.map(\.prompt))
        XCTAssertEqual(file.read()?.turns.map(\.prompt), chat.turns.map(\.prompt))
    }
}

/// A Mac that gives a chat's turns once it has any, and fails before.
@MainActor
private final class MobileRemoteTurnsBackend: BrowserAskBackend {
    var turns: [BrowserAskTurn]?

    func providers() async -> [BrowserAskProvider] { [] }
    func run(_: BrowserAskTurnRequest) -> AsyncStream<BrowserAskEvent> { AsyncStream { $0.finish() } }
    func stop(threadID _: UUID, turnID _: UUID, remoteSessionID _: UUID?, hostDeviceID _: UUID?) async {}
    func answer(approvalID _: UUID, allowed _: Bool, always _: Bool, hostDeviceID _: UUID?) async -> Bool { false }
    func turns(of _: UUID, on _: UUID) async throws -> [BrowserAskTurn] {
        guard let turns else { throw CancellationError() }
        return turns
    }
    func shutdown() async {}
}

private enum MobileBrowserInteropTestError: Error {
    case timedOut
    case listenerFailed
}

private final class MobileDownloadHTTPServer: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "com.pauldavis.ohm.tests.mobile-download")
    private let responseData: Data
    /// The page `GET /page` answers with, when the server has one.
    private let pageResponseData: Data?

    init(
        payload: Data,
        filename: String,
        mimeType: String = "application/octet-stream",
        pageHTML: String? = nil
    ) throws {
        listener = try NWListener(using: .tcp, on: .any)
        pageResponseData = pageHTML.map { html in
            Data(
                """
                HTTP/1.1 200 OK\r
                Content-Type: text/html\r
                Content-Length: \(html.utf8.count)\r
                Connection: close\r
                \r
                \(html)
                """.utf8
            )
        }
        let header = """
            HTTP/1.1 200 OK\r
            Content-Type: \(mimeType)\r
            Content-Disposition: attachment; filename="\(filename)"\r
            Content-Length: \(payload.count)\r
            Connection: close\r
            \r

            """
        responseData = Data(header.utf8) + payload
        listener.newConnectionHandler = { [weak self] connection in
            self?.serve(connection)
        }
    }

    func start() async throws -> UInt16 {
        try await withCheckedThrowingContinuation { continuation in
            listener.stateUpdateHandler = { [weak self] state in
                guard let self else { return }
                switch state {
                case .ready:
                    guard let port = listener.port else {
                        listener.stateUpdateHandler = nil
                        continuation.resume(throwing: MobileBrowserInteropTestError.listenerFailed)
                        return
                    }
                    listener.stateUpdateHandler = nil
                    continuation.resume(returning: port.rawValue)
                case .failed:
                    listener.stateUpdateHandler = nil
                    continuation.resume(throwing: MobileBrowserInteropTestError.listenerFailed)
                default:
                    break
                }
            }
            listener.start(queue: queue)
        }
    }

    func stop() {
        listener.cancel()
    }

    private func serve(_ connection: NWConnection) {
        connection.stateUpdateHandler = { [weak self, weak connection] state in
            guard state == .ready, let self, let connection else { return }
            connection.receive(minimumIncompleteLength: 1, maximumLength: 32_768) {
                [weak self, weak connection] data, _, _, error in
                guard let self, let connection, data != nil, error == nil else {
                    connection?.cancel()
                    return
                }
                let request = data.flatMap { String(data: $0, encoding: .utf8) }?.lowercased()
                let response: Data
                if let request,
                    request.hasPrefix("post /form ") || (request.hasPrefix("get /site ") && request.contains("mobile/"))
                {
                    response = Data(
                        "HTTP/1.1 303 See Other\r\nLocation: /page\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
                            .utf8)
                } else if let request,
                    request.hasPrefix("get /page ") || request.hasPrefix("get /site ")
                        || request.hasPrefix("get /form ")
                {
                    response = pageResponseData ?? responseData
                } else {
                    response = responseData
                }
                connection.send(
                    content: response,
                    contentContext: .defaultMessage,
                    isComplete: true,
                    completion: .contentProcessed { _ in connection.cancel() }
                )
            }
        }
        connection.start(queue: queue)
    }
}
