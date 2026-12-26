import AppKit
import CoreServices
import Foundation
import ImageIO
import UniformTypeIdentifiers
import WebKit
import XCTest

@testable import Ohm

final class BrowserDownloadTransferTests: XCTestCase {
    // MARK: - Types

    @MainActor
    private final class DownloadEngine: EngineBinding {
        let integration = BrowserEngineRegistration.webKit
        var approvals: [ApproveEngineDownload] = []

        func attach(to engines: Engines) {}
        func run(_ command: EngineCommand) {
            if case .approveEngineDownload(let approval) = command { approvals.append(approval) }
        }
    }

    @MainActor
    private final class WebDownload: NSObject, WKNavigationDelegate {
        // MARK: - Variables

        let binding = WebKitEngineBinding(keepsProfilesInMemory: true)
        let server: BrowserPrivacyHTTPServer
        let page: WebKitEnginePage
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        var destination: URL { folder.appending(path: "report.txt") }
        var duringPlacement: (() -> Void)?
        lazy var downloads = makeDownloads()

        private var automatic: WKDownload?

        // MARK: - Initializers

        init(server: BrowserPrivacyHTTPServer, profileID: UUID = UUID(), isPrivate: Bool = true) async throws {
            let configuration = WKWebViewConfiguration()
            configuration.websiteDataStore = .nonPersistent()
            page = WebKitEnginePage(
                id: UUID(), profileID: profileID, webView: WKWebView(frame: .zero, configuration: configuration),
                contentRuleLists: [], ownsUserContentController: true, isPrivate: isPrivate)
            self.server = server
            super.init()
            server.overrideResponse = { _ in ("200 OK", "Content-Type: text/plain\r\n", Data("report".utf8)) }
            try await server.start()
        }

        // MARK: - Actions - Downloads

        private func makeDownloads() -> WebKitDownloads {
            WebKitDownloads(binding: binding) { [weak self] staging, destination, quarantine in
                let placed = try await BrowserDownloadTransfer.finish(
                    from: staging, to: destination, quarantine: quarantine)
                self?.duringPlacement?()
                return placed
            }
        }

        func automaticDownload() async throws -> (String, WKDownload) {
            automatic = nil
            let url = server.url(host: "127.0.0.1", path: "/report.txt")
            page.webView.navigationDelegate = self
            page.webView.loadHTMLString("<script>location.href='\(url.absoluteString)'</script>", baseURL: nil)
            try await wait { self.automatic != nil }
            return (try XCTUnwrap(downloads.activeIDs.first), try XCTUnwrap(automatic))
        }

        func webView(
            _ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse
        ) async -> WKNavigationResponsePolicy {
            navigationResponse.response.url?.host() == "127.0.0.1" ? .download : .allow
        }

        func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
            downloads.start(download, from: page, isUserInitiated: false)
            automatic = download
        }

        func start() async throws -> (String, WKDownload) {
            let request = URLRequest(url: server.url(host: "127.0.0.1", path: "/report.txt"))
            let download: WKDownload = await withCheckedContinuation { continuation in
                page.webView.startDownload(using: request) { [self] download in
                    downloads.start(download, from: page, isUserInitiated: true)
                    continuation.resume(returning: download)
                }
            }
            return (try XCTUnwrap(downloads.activeIDs.first), download)
        }

        func prompt() async throws -> UUID {
            try await wait { !self.downloads.destinationIDs.isEmpty }
            return try XCTUnwrap(downloads.destinationIDs.first)
        }

        func wait(_ ready: () -> Bool) async throws {
            let deadline = ContinuousClock.now + .seconds(5)
            while !ready(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
            XCTAssertTrue(ready())
        }

        func stop() {
            for id in downloads.activeIDs { downloads.remove(id) }
            server.stop()
            try? FileManager.default.removeItem(at: folder)
        }
    }

    // MARK: - Actions - WebKit

    @MainActor
    func testWebKitReleasesCompletionAndRemovesFilesCanceledDuringPlacement() async throws {
        let fixture = try await WebDownload(server: BrowserPrivacyHTTPServer())
        defer { fixture.stop() }
        let downloads = fixture.downloads
        for cancel in [false, true] {
            let (id, download) = try await fixture.start()
            let prompt = try await fixture.prompt()
            if cancel { fixture.duringPlacement = { downloads.cancel(id) } }
            downloads.settle(.init(promptID: prompt, path: fixture.destination.path))
            try await fixture.wait { downloads.activeIDs.isEmpty }
            XCTAssertNil(download.delegate)
            XCTAssertTrue(downloads.destinationIDs.isEmpty)
            XCTAssertTrue(downloads.blockedIDs.isEmpty)
            if cancel {
                XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.destination.path))
            } else {
                XCTAssertEqual(try Data(contentsOf: fixture.destination), Data("report".utf8))
                try FileManager.default.removeItem(at: fixture.destination)
            }
        }
    }

    @MainActor
    func testWebKitFailureAndCancellationDrainPendingDestinationsOnce() async throws {
        let fixture = try await WebDownload(server: BrowserPrivacyHTTPServer())
        defer { fixture.stop() }
        let downloads = fixture.downloads
        for fail in [true, false] {
            let (id, download) = try await fixture.start()
            let prompt = try await fixture.prompt()
            if fail {
                downloads.download(download, didFailWithError: URLError(.networkConnectionLost), resumeData: nil)
            } else {
                downloads.cancel(id)
            }
            try await fixture.wait { downloads.activeIDs.isEmpty }
            XCTAssertNil(download.delegate)
            XCTAssertTrue(downloads.destinationIDs.isEmpty)
            downloads.settle(.init(promptID: prompt, path: fixture.destination.path))
            downloads.downloadDidFinish(download)
            XCTAssertTrue(downloads.activeIDs.isEmpty)
            XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.destination.path))
        }
    }

    @MainActor
    func testWebKitBlockedRequestReplaysOnceAndPrivateRemovalDropsTheRetry() async throws {
        let fixture = try await WebDownload(server: BrowserPrivacyHTTPServer())
        defer { fixture.stop() }
        let downloads = fixture.downloads
        let (id, original) = try await fixture.automaticDownload()
        try await fixture.wait { downloads.blockedIDs.contains(id) }
        XCTAssertNil(original.delegate)
        downloads.approve(id)
        downloads.approve(id)
        XCTAssertTrue(downloads.blockedIDs.isEmpty)
        let prompt = try await fixture.prompt()
        XCTAssertEqual(fixture.server.requests.map(\.path), ["/report.txt", "/report.txt"])
        downloads.cancel(id)
        downloads.remove(id)
        downloads.settle(.init(promptID: prompt, path: fixture.destination.path))
        XCTAssertTrue(downloads.destinationIDs.isEmpty)
        XCTAssertTrue(downloads.activeIDs.isEmpty)

        let (other, _) = try await fixture.automaticDownload()
        try await fixture.wait { downloads.blockedIDs.contains(other) }
        downloads.remove(other)
        downloads.approve(other)
        XCTAssertTrue(downloads.activeIDs.isEmpty)
        XCTAssertTrue(downloads.blockedIDs.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.destination.path))
    }

    @MainActor
    func testBlockedAutomaticDownloadResetOnNavigationFailsInCoreLedger() async throws {
        let server = try BrowserPrivacyHTTPServer()
        let seed = SessionState.Seed.preview
        let profileID = try XCTUnwrap(seed.spaces.first?.profileID)
        let fixture = try await WebDownload(server: server, profileID: profileID, isPrivate: false)
        defer { fixture.stop() }
        let core = OhmKernel()
        let center = BrowserDownloadCenter(core: core)
        core.engines.register(fixture.binding, isDefault: true)
        try core.send(OpenWorkspace(kind: .persistent, seed: seed))
        let downloads = fixture.downloads

        let (id, _) = try await fixture.automaticDownload()
        try await fixture.wait { downloads.blockedIDs.contains(id) }
        core.drain()
        let blocked = try XCTUnwrap(center.items.first { $0.filename == "report.txt" })
        XCTAssertEqual(blocked.phase, .blockedAutomaticDownload)

        downloads.resetAutomaticSequence(of: fixture.page.id)
        core.drain()
        XCTAssertTrue(downloads.blockedIDs.isEmpty)
        XCTAssertTrue(downloads.activeIDs.isEmpty)
        let failed = try XCTUnwrap(center.item(blocked.id))
        XCTAssertEqual(failed.phase, .failed)
        XCTAssertTrue(failed.message?.contains("Reload the original page") == true, failed.message ?? "")
        center.restart(blocked.id)
        core.drain()
        XCTAssertNotEqual(center.item(blocked.id)?.phase, .preparing)
    }

    // MARK: - Actions - Transfers

    @MainActor
    func testAllowDownloadApprovesOnlyTheSelectedBlockedTransferOnce() throws {
        let core = OhmKernel()
        let engine = DownloadEngine()
        core.engines.register(engine, isDefault: true)
        let center = BrowserDownloadCenter(core: core)
        let seed = SessionState.Seed.preview
        try core.send(OpenWorkspace(kind: .persistent, seed: seed))
        let profileID = try XCTUnwrap(seed.spaces.first?.profileID)
        for id in ["first", "second"] {
            let transfer = EngineDownload(
                downloadID: id, profileID: profileID, sourcePageID: nil, filename: "\(id).pdf", path: nil,
                received: 0, total: 0, startedAt: .now, restored: false, paused: false, state: .blocked,
                warning: nil, interruption: nil, failureDetail: nil, approvalToken: "retry-\(id)",
                canPause: false, canResume: false)
            core.engines.report(EngineDownloadChanged(download: transfer), from: engine)
        }
        core.drain()
        let selected = try XCTUnwrap(center.items.first { $0.filename == "first.pdf" })
        XCTAssertTrue(selected.phase.canRetry)
        center.restart(selected.id)
        center.restart(selected.id)

        XCTAssertEqual(center.item(selected.id)?.phase, .preparing)
        XCTAssertEqual(center.items.first { $0.filename == "second.pdf" }?.phase, .blockedAutomaticDownload)
        XCTAssertEqual(
            engine.approvals,
            [ApproveEngineDownload(profileID: profileID, downloadID: "first", approvalToken: "retry-first")])
    }

    @MainActor
    func testNativeSaveRequiresApprovalForDeceptiveFilenameBeforeSelectingDestination() async throws {
        var approvalRequests = 0
        var destinationRequests = 0
        let center = BrowserDownloadCenter(
            approveRiskyDownload: { assessment, _, spaceName, _ in
                approvalRequests += 1
                XCTAssertTrue(assessment.reasons.contains(.deceptiveFilename))
                XCTAssertEqual(spaceName, "Work")
                return false
            },
            resolveDownloadDestination: { _, _, _ in
                destinationRequests += 1
                return .cancelled
            })
        await center.saveData(
            try nativeSavePDFFixture(), suggestedFilename: "invoice\u{202E}fdp.sh", mimeType: "application/pdf",
            originatingURL: URL(string: "https://pdf.ohm.test/")!,
            assignment: BrowserSpaceRuntimeAssignment(spaceID: UUID(), profileID: UUID()), spaceName: "Work")
        XCTAssertEqual(approvalRequests, 1)
        XCTAssertEqual(destinationRequests, 0)
        guard case .canceled = center.items.first?.phase else { return XCTFail("Rejected save must be canceled") }
    }

    private func nativeSavePDFFixture() throws -> Data {
        let data = NSMutableData()
        var bounds = CGRect(x: 0, y: 0, width: 100, height: 100)
        let consumer = try XCTUnwrap(CGDataConsumer(data: data))
        let context = try XCTUnwrap(CGContext(consumer: consumer, mediaBox: &bounds, nil))
        context.beginPDFPage(nil)
        context.fill(CGRect(x: 10, y: 10, width: 25, height: 25))
        context.endPDFPage()
        context.closePDF()
        return data as Data
    }

    @MainActor
    func testFinishingAWebDownloadAppliesSystemQuarantineMetadataWithCleanedSourceLink() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let staging = directory.appendingPathComponent("staging/source.txt")
        let destination = directory.appendingPathComponent("Downloads/report.txt")
        let sourceURL = try XCTUnwrap(URL(string: "https://downloads.example/report.txt?utm_source=newsletter"))
        let core = OhmKernel()
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(
            at: staging.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try FileManager.default.createDirectory(
            at: destination.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data("hello".utf8).write(to: staging)

        let quarantine = BrowserDownloadQuarantine(
            sourceLink: core.linkToCopy(sourceURL),
            timestamp: Date(timeIntervalSince1970: 1_000),
            agentName: "Ohm Tests",
            agentBundleIdentifier: "com.pauldavis.ohm.tests"
        )
        let builtProperties = BrowserPlatformDownloadQuarantine.properties(for: quarantine)
        XCTAssertEqual(
            (builtProperties[kLSQuarantineOriginURLKey as String] as? URL)?.absoluteString,
            "https://downloads.example/report.txt"
        )
        XCTAssertEqual(
            (builtProperties[kLSQuarantineDataURLKey as String] as? URL)?.absoluteString,
            "https://downloads.example/report.txt"
        )

        try await BrowserDownloadTransfer.finish(
            from: staging,
            to: destination,
            quarantine: quarantine
        )

        let properties = try destination.resourceValues(forKeys: [.quarantinePropertiesKey])
            .quarantineProperties
        XCTAssertNotNil(properties)
        XCTAssertFalse((properties?["LSQuarantineAgentName"] as? String)?.isEmpty ?? true)
    }

    func testFinishingAPrivateDownloadOmitsSourceURLFromQuarantineMetadata() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let staging = directory.appendingPathComponent("staging/private.txt")
        let destination = directory.appendingPathComponent("Downloads/private.txt")
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(
            at: staging.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try FileManager.default.createDirectory(
            at: destination.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data("secret".utf8).write(to: staging)

        let quarantine = BrowserDownloadQuarantine(
            sourceLink: nil,
            timestamp: Date(timeIntervalSince1970: 1_000),
            agentName: "Ohm Tests",
            agentBundleIdentifier: "com.pauldavis.ohm.tests"
        )
        let builtProperties = BrowserPlatformDownloadQuarantine.properties(for: quarantine)
        XCTAssertNil(builtProperties[kLSQuarantineOriginURLKey as String])
        XCTAssertNil(builtProperties[kLSQuarantineDataURLKey as String])

        try await BrowserDownloadTransfer.finish(
            from: staging,
            to: destination,
            quarantine: quarantine
        )

        let properties = try destination.resourceValues(forKeys: [.quarantinePropertiesKey])
            .quarantineProperties
        XCTAssertNotNil(properties)
        XCTAssertNil(properties?[kLSQuarantineOriginURLKey as String])
        XCTAssertNil(properties?[kLSQuarantineDataURLKey as String])
    }

    @MainActor
    func testPrivateSpaceDataSaveOmitsQuarantineSourceURL() async throws {
        let core = OhmKernel()
        let ordinaryChanges = try core.send(OpenWorkspace(kind: .persistent, seed: SessionState.Seed.preview))
        guard
            case .workspaceOpened(let ordinaryOpened) = ordinaryChanges.first(where: {
                if case .workspaceOpened = $0 { return true }
                return false
            })
        else {
            return XCTFail("Expected ordinary workspace to open")
        }
        let privateChanges = try core.send(OpenWorkspace(kind: .private, seed: nil))
        guard
            case .workspaceOpened(let privateOpened) = privateChanges.first(where: {
                if case .workspaceOpened = $0 { return true }
                return false
            })
        else {
            return XCTFail("Expected private workspace to open")
        }
        let ordinarySpace = try XCTUnwrap(ordinaryOpened.session.spaces.first)
        let privateSpace = try XCTUnwrap(privateOpened.session.spaces.first)
        let center = BrowserDownloadCenter(core: core)
        let ordinaryItemID = center.begin(profileID: ordinarySpace.profileID, filename: "public.txt")
        let privateItemID = center.begin(profileID: privateSpace.profileID, filename: "note.txt")
        let unknownItemID = center.begin(profileID: UUID(), filename: "unknown.txt")
        let sourceURL = try XCTUnwrap(URL(string: "https://private.example/note.txt?utm_source=tracker"))

        XCTAssertEqual(
            center.quarantine(for: ordinaryItemID, originatingURL: sourceURL).sourceURL?.absoluteString,
            "https://private.example/note.txt"
        )
        XCTAssertNil(center.quarantine(for: privateItemID, originatingURL: sourceURL).sourceURL)
        XCTAssertNil(center.quarantine(for: unknownItemID, originatingURL: sourceURL).sourceURL)
    }

}
