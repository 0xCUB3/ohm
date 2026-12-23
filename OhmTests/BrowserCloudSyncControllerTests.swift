import CloudKit
import Foundation
import XCTest

@testable import Ohm

@MainActor
final class BrowserCloudSyncControllerTests: XCTestCase {
    /// A core that cannot answer for this device's journal stops the start
    /// before anything reaches iCloud: its refusal never reads as a device
    /// with nothing to keep, which would take the cloud's content instead.
    func testAComparisonTheCoreRefusesStopsSyncWithoutTakingTheCloud() async throws {
        let core = try awaitingAccountDecision(OhmKernel())
        let factory = TestBrowserCloudSyncTransportFactory()
        let controller = BrowserCloudSyncController(
            core: core,
            configuration: testConfiguration,
            remoteService: TestBrowserCloudSyncRemoteService(
                accountState: .available,
                snapshot: try await cloudRecords(of: SessionState.Seed(spaces: [.blank(number: 1)]))),
            transportFactory: factory
        )

        await controller.start()

        guard controller.status.phase == .failed else { return XCTFail("Sync started over a refused comparison.") }
        XCTAssertTrue(factory.transports.isEmpty)
        XCTAssertNil(controller.conflict)
        XCTAssertTrue(try core.query(CloudTransport()).awaitsAccountDecision)
    }

    func testDisablingSyncMidSeedReplaceLeavesSessionUntouchedAndReleasesRun() async throws {
        let device = try BrowserStoredSessionHarness(seed: nil)
        let originalSpaceIDs = try device.stored().session.spaces.map(\.id)
        let remoteRecords = try await cloudRecords(of: SessionState.Seed(spaces: [.blank(number: 1)]))
        let remote = GatedBrowserCloudSyncRemoteService(accountState: .available, snapshot: remoteRecords)
        let factory = TestBrowserCloudSyncTransportFactory()
        let controller = BrowserCloudSyncController(
            core: device.core,
            configuration: testConfiguration,
            remoteService: remote,
            transportFactory: factory
        )

        let startTask = Task { await controller.start() }
        await remote.waitUntilFirstSnapshotStarts()
        controller.isEnabled = false
        await remote.resumeFirstSnapshot()
        await startTask.value

        XCTAssertEqual(controller.status.phase, .disabled)
        XCTAssertEqual(try device.stored().session.spaces.map(\.id), originalSpaceIDs)
        XCTAssertTrue(factory.transports.isEmpty)

        // Turning sync back on starts cleanly, proving the stale run released IsRunning.
        await remote.setSnapshot([])
        controller.isEnabled = true
        await remote.waitForSnapshotCalls(2)
        await remote.resumeSecondSnapshot()
        let snapshotCalls = await remote.snapshotCallCount
        XCTAssertEqual(snapshotCalls, 2)
    }

    func testChangingAccountMidSeedReplaceLeavesSessionUntouchedAndRestarts() async throws {
        let device = try BrowserStoredSessionHarness(seed: nil)
        let originalSpaceIDs = try device.stored().session.spaces.map(\.id)
        let remoteSeed = SessionState.Seed(spaces: [.blank(number: 1)])
        let staleSpaceIDs = remoteSeed.spaces.map(\.id)
        let remoteRecords = try await cloudRecords(of: remoteSeed)
        let remote = GatedBrowserCloudSyncRemoteService(accountState: .available, snapshot: remoteRecords)
        let factory = TestBrowserCloudSyncTransportFactory()
        let controller = BrowserCloudSyncController(
            core: device.core,
            configuration: testConfiguration,
            remoteService: remote,
            transportFactory: factory
        )

        let startTask = Task { await controller.start() }
        await remote.waitUntilFirstSnapshotStarts()
        await controller.accountAvailabilityDidChange()
        await remote.setSnapshot([])
        await remote.resumeFirstSnapshot()
        await startTask.value

        // Call 2 is gated so we verify call 1 never replaced the disposable seed
        // while proving IsRunning was released and the queued restart ran.
        await remote.waitForSnapshotCalls(2)
        XCTAssertEqual(try device.stored().session.spaces.map(\.id), originalSpaceIDs)
        await remote.resumeSecondSnapshot()
        let snapshotCalls = await remote.snapshotCallCount
        XCTAssertEqual(snapshotCalls, 2)
        XCTAssertNotEqual(try device.stored().session.spaces.map(\.id), staleSpaceIDs)
    }

    private var testConfiguration: BrowserCloudSyncConfiguration {
        BrowserCloudSyncConfiguration(containerIdentifier: "iCloud.com.pauldavis.ohm")
    }

    /// What another device holding `session` keeps in iCloud.
    /// `core`, with its transport waiting for the person's account decision.
    private func awaitingAccountDecision(_ core: OhmKernel) throws -> OhmKernel {
        try core.transport(OpenCloudTransport(recordSchema: BrowserCloudRecordCodec.currentSchemaVersion, legacy: nil))
        try core.transport(ObserveCloudAccountChange(transition: .switchAccounts))
        return core
    }

    private func cloudRecords(of session: SessionState.Seed) async throws -> [SyncRecord] {
        let other = try BrowserStoredSessionHarness(
            seed: session, syncDeviceID: UUID(uuidString: "30000000-0000-0000-0000-000000000001")!)
        return try await other.pendingRecords()
    }
}

private actor GatedBrowserCloudSyncRemoteService: BrowserCloudSyncRemoteService {
    private let state: CloudAccountState
    private var snapshot: [SyncRecord]
    private var calls = 0
    private var firstStarted = false
    private var firstStartedWaiter: CheckedContinuation<Void, Never>?
    private var firstGate: CheckedContinuation<Void, Never>?
    private var secondGate: CheckedContinuation<Void, Never>?
    private var callWaiters: [(target: Int, continuation: CheckedContinuation<Void, Never>)] = []

    init(accountState: CloudAccountState, snapshot: [SyncRecord]) {
        state = accountState
        self.snapshot = snapshot
    }

    var snapshotCallCount: Int { calls }

    func hasRequiredEntitlement() async -> Bool { true }

    func accountState() async throws -> CloudAccountState { state }

    func setSnapshot(_ records: [SyncRecord]) {
        snapshot = records
    }

    func waitUntilFirstSnapshotStarts() async {
        if firstStarted { return }
        await withCheckedContinuation { continuation in
            firstStartedWaiter = continuation
        }
    }

    func resumeFirstSnapshot() {
        firstGate?.resume()
        firstGate = nil
    }

    func resumeSecondSnapshot() {
        secondGate?.resume()
        secondGate = nil
    }

    func waitForSnapshotCalls(_ target: Int) async {
        if calls >= target { return }
        await withCheckedContinuation { continuation in
            callWaiters.append((target: target, continuation: continuation))
        }
    }

    func loadSnapshot() async throws -> [SyncRecord] {
        calls += 1
        let currentCall = calls
        if currentCall == 1 {
            firstStarted = true
            firstStartedWaiter?.resume()
            firstStartedWaiter = nil
            let captured = snapshot
            await withCheckedContinuation { continuation in
                firstGate = continuation
            }
            notifyWaiters()
            return captured
        }
        if currentCall == 2 {
            let captured = snapshot
            notifyWaiters()
            await withCheckedContinuation { continuation in
                secondGate = continuation
            }
            return captured
        }
        notifyWaiters()
        return snapshot
    }

    private func notifyWaiters() {
        let ready = callWaiters.filter { calls >= $0.target }
        callWaiters.removeAll { calls >= $0.target }
        for waiter in ready {
            waiter.continuation.resume()
        }
    }

    nonisolated func message(for error: any Error) -> String {
        String(describing: error)
    }
}

private actor TestBrowserCloudSyncRemoteService: BrowserCloudSyncRemoteService {
    private let state: CloudAccountState
    private let snapshot: [SyncRecord]

    init(accountState: CloudAccountState, snapshot: [SyncRecord] = []) {
        state = accountState
        self.snapshot = snapshot
    }

    func hasRequiredEntitlement() async -> Bool { true }

    func accountState() async throws -> CloudAccountState { state }

    func loadSnapshot() async throws -> [SyncRecord] { snapshot }

    nonisolated func message(for error: any Error) -> String {
        String(describing: error)
    }
}

@MainActor
private final class TestBrowserCloudSyncTransportFactory: BrowserCloudSyncTransportFactory {
    private(set) var transports: [TestBrowserCloudSyncTransport] = []

    func makeTransport(
        statusHandler: @escaping @Sendable (BrowserCloudSyncStatus) async -> Void,
        activityHandler: @escaping @Sendable (BrowserCloudSyncActivity) async -> Void
    ) throws -> any BrowserCloudSyncTransport {
        let transport = TestBrowserCloudSyncTransport(statusHandler: statusHandler)
        transports.append(transport)
        return transport
    }
}

private actor TestBrowserCloudSyncTransport: BrowserCloudSyncTransport {
    private let statusHandler: @Sendable (BrowserCloudSyncStatus) async -> Void

    init(statusHandler: @escaping @Sendable (BrowserCloudSyncStatus) async -> Void) {
        self.statusHandler = statusHandler
    }

    func start() async {
        await statusHandler(.idle)
    }

    func syncNow() async throws {
        await statusHandler(.idle)
    }

    func stop() async {}

    func pullFromICloud() async throws -> Int { 0 }

    func notifyLocalChanges() async {}
}
