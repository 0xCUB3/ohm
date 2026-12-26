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
