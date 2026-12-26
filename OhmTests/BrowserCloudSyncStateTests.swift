import CloudKit
import Foundation
import XCTest

@testable import Ohm

final class BrowserCloudSyncStateTests: XCTestCase {
    // MARK: - Actions - Uploads

    @MainActor
    func testUploadPreparationFailuresReachTheExchangeAndLeaveTheJournalPending() async throws {
        let device = try await BrowserStoredSessionHarness.staged(seed: .preview)
        let core = device.core
        try core.transport(OpenCloudTransport(recordSchema: BrowserCloudRecordCodec.currentSchemaVersion, legacy: nil))
        let pending = try core.query(PendingUploads())
        let codec = BrowserCloudRecordCodec()
        let first = try XCTUnwrap(pending.records.first)
        let id = codec.recordID(for: first)
        let refusal = Rejection.syncStagingRefused(.init(reason: .invalidSession))

        func engine(_ configure: (inout BrowserCloudUploadSource.Queries) -> Void) throws -> BrowserCloudSyncEngine {
            var queries = BrowserCloudUploadSource.Queries(core: core)
            configure(&queries)
            return try BrowserCloudSyncEngine(
                database: CKContainer.default().privateCloudDatabase, core: core, uploadQueries: queries)
        }
        func checkFailure(_ engine: BrowserCloudSyncEngine) async throws {
            let status = await engine.status
            XCTAssertEqual(status, .failed(refusal.explanation))
            do {
                try await engine.throwIfEventFailed()
                XCTFail("The exchange ignored a refused upload query")
            } catch {
                XCTAssertEqual(error as? BrowserCloudSyncError, .remoteChangeNotApplied(refusal.explanation))
            }
            XCTAssertEqual(try core.query(PendingUploads()), pending)
        }

        let enumeration = try engine { $0.pending = { _ in throw refusal } }
        let list = await enumeration.pendingUploads()
        XCTAssertNil(list)
        try await checkFailure(enumeration)

        let initial = try engine { $0.records = { _ in throw refusal } }
        let chunk = await initial.prepareUploads(for: [id])
        XCTAssertNil(chunk)
        try await checkFailure(initial)

        let fields = try engine { $0.fields = { _ in throw refusal } }
        let batch = await fields.prepareUploads(for: [id])
        XCTAssertNil(batch)
        try await checkFailure(fields)

        let later = try engine {
            $0.records = { query in
                if query.records.contains(first) { throw refusal }
                return UploadBatch(records: [], gone: [])
            }
        }
        let skipped = (0..<BrowserCloudUploadSource.chunkSize).map { _ in
            codec.recordID(for: SyncRecordReference(kind: .tab, id: UUID()))
        }
        let prepared = await later.prepareUploads(for: skipped + [id])
        let source = try XCTUnwrap(prepared?.0)
        let intentional = await later.upload(for: skipped[0], from: source)
        XCTAssertTrue(intentional is BrowserCloudUploadSkipped)
        try await later.throwIfEventFailed()
        let failed = await later.upload(for: id, from: source)
        XCTAssertNil(failed)
        try await checkFailure(later)
    }

    @MainActor
    func testEmptyStoppedAndPausedUploadsDoNotReportQueryFailures() async throws {
        let core = OhmKernel()
        try core.transport(OpenCloudTransport(recordSchema: BrowserCloudRecordCodec.currentSchemaVersion, legacy: nil))
        var queries = BrowserCloudUploadSource.Queries(core: core)
        let refusal = Rejection.syncStagingRefused(.init(reason: .invalidSession))
        queries.pending = { _ in throw refusal }
        queries.records = { _ in throw refusal }
        queries.fields = { _ in throw refusal }
        let engine = try BrowserCloudSyncEngine(
            database: CKContainer.default().privateCloudDatabase, core: core, uploadQueries: queries)
        let empty = await engine.prepareUploads(for: [])
        XCTAssertTrue(empty?.1.isEmpty == true)
        await engine.stop()
        _ = await engine.pendingUploads()
        let stopped = await engine.status
        XCTAssertEqual(stopped, .stopped)
        try await engine.throwIfEventFailed()
        try core.transport(ObserveCloudAccountChange(transition: .switchAccounts))
        let paused = try BrowserCloudSyncEngine(
            database: CKContainer.default().privateCloudDatabase, core: core, uploadQueries: queries)
        _ = await paused.pendingUploads()
        try await paused.syncNow()
        let status = await paused.status
        XCTAssertEqual(status, .pausedForAccountConfirmation)
        try await paused.throwIfEventFailed()
    }

    // MARK: - Actions - Zones

    /// Ohm rebuilds a zone iCloud lost only when this device holds the
    /// surviving copy; a deletion or a purge is somebody's decision.
    func testRemovingOhmsICloudDataIsNotImmediatelyUndone() {
        XCTAssertFalse(BrowserCloudSyncEngine.loss(afterZoneDeletion: .purged).restoresLocalRecords)
        XCTAssertFalse(BrowserCloudSyncEngine.loss(afterZoneDeletion: .deleted).restoresLocalRecords)
        XCTAssertTrue(BrowserCloudSyncEngine.loss(afterZoneDeletion: .encryptedDataReset).restoresLocalRecords)
    }
}
