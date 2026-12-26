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

    private func waitUntil(
        timeout: TimeInterval,
        condition: @escaping @MainActor () async throws -> Bool
    ) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while try await !condition() {
            if Date() >= deadline {
                throw MobileBrowserInteropTestError.timedOutWaitingForDownload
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

    func testAskWebLinkMenuAndSelectionCopyUseSuperCopy() throws {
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

        let fileURL = try XCTUnwrap(URL(string: "ohm-file:///tmp/report.pdf"))
        let schemelessText = "www.example.com/?utm_source=x&id=9"
        let schemelessURL = try XCTUnwrap(URL(string: "http://\(schemelessText)"))
        let encodedDisplay = "https://example.com/café?utm_source=x&id=11"
        let encodedURL = try XCTUnwrap(URL(string: encodedDisplay, encodingInvalidCharacters: true))
        let siteMark = OrbitAskSiteMark.letter
        let rich = NSMutableAttributedString()
        rich.append(NSAttributedString(string: "\t1.\t", attributes: [.orbitSource: "1. "]))
        rich.append(
            NSAttributedString(string: "web", attributes: [.link: rawURL, .orbitSource: rawURL.absoluteString]))
        rich.append(NSAttributedString(string: " "))
        rich.append(NSAttributedString(string: "str", attributes: [.link: rawURL.absoluteString]))
        rich.append(NSAttributedString(string: " "))
        rich.append(NSAttributedString(string: "file", attributes: [.link: fileURL]))
        rich.append(NSAttributedString(string: " "))
        rich.append(
            NSAttributedString(
                string: rawURL.absoluteString, attributes: [.link: rawURL, .orbitSource: rawURL.absoluteString]))
        rich.append(NSAttributedString(string: " "))
        rich.append(
            NSAttributedString(
                string: siteMark, attributes: [.link: schemelessURL, .orbitSite: "example.com", .orbitSource: ""]))
        rich.append(
            NSAttributedString(
                string: "example.com", attributes: [.link: schemelessURL, .orbitSource: schemelessText]))
        rich.append(NSAttributedString(string: " "))
        // Cached favicon U+2060 sharing `.link` with a percent-decoded visible URL (no `.orbitSource`).
        rich.append(
            NSAttributedString(
                string: siteMark, attributes: [.link: encodedURL, .orbitSite: "example.com", .orbitSource: ""]))
        rich.append(NSAttributedString(string: encodedDisplay, attributes: [.link: encodedURL]))
        rich.append(NSAttributedString(string: " "))
        rich.append(NSAttributedString(string: "x=1.5", attributes: [.orbitSource: "$x=1.5$"]))

        let cleaned = OrbitAskTextView.sanitizedRichText(rich) { core.linkToCopy($0) }
        XCTAssertEqual(cleaned.attribute(.link, at: 4, effectiveRange: nil) as? URL, expectedURL)
        XCTAssertEqual(cleaned.attribute(.link, at: 8, effectiveRange: nil) as? URL, expectedURL)
        XCTAssertEqual(cleaned.attribute(.link, at: 12, effectiveRange: nil) as? URL, fileURL)
        let cleanedPlain = OrbitAskTextView.plainText(of: cleaned)
        XCTAssertFalse(cleanedPlain.contains("utm_source"), cleanedPlain)
        XCTAssertTrue(cleanedPlain.hasPrefix("1. "), cleanedPlain)
        XCTAssertTrue(cleanedPlain.contains(expectedURL.absoluteString), cleanedPlain)
        XCTAssertTrue(cleanedPlain.contains("http://www.example.com/?id=9"), cleanedPlain)
        XCTAssertTrue(cleanedPlain.contains("id=11"), cleanedPlain)
        XCTAssertTrue(cleanedPlain.contains("$x=1.5$"), cleanedPlain)
        XCTAssertFalse(cleanedPlain.contains("http://1."), cleanedPlain)
        XCTAssertFalse(cleanedPlain.contains("http://$x=1.5$"), cleanedPlain)

        let stripped = OrbitAskTextView.sanitizedRichText(rich) { _ in nil }
        XCTAssertNil(stripped.attribute(.link, at: 4, effectiveRange: nil))
        XCTAssertNil(stripped.attribute(.link, at: 8, effectiveRange: nil))
        XCTAssertEqual(stripped.attribute(.link, at: 12, effectiveRange: nil) as? URL, fileURL)
        let strippedPlain = OrbitAskTextView.plainText(of: stripped)
        XCTAssertFalse(strippedPlain.contains("utm_source"), strippedPlain)
        XCTAssertTrue(strippedPlain.hasPrefix("1. "), strippedPlain)
        XCTAssertTrue(strippedPlain.contains("$x=1.5$"), strippedPlain)
        XCTAssertFalse(strippedPlain.contains("http://1."), strippedPlain)
        XCTAssertFalse(strippedPlain.contains("http://$x=1.5$"), strippedPlain)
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
    case timedOutWaitingForDownload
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
                let response =
                    request?.hasPrefix("get /page ") == true ? pageResponseData ?? responseData : responseData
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
