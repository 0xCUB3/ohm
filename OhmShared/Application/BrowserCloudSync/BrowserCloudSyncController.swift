import Foundation
import Observation

/// What attempting to restore a fresh session from iCloud returned.
enum BrowserCloudRestoreOutcome: Equatable, Sendable {
    case restored
    case empty
    case unavailable
}

/// Executes the iCloud sync steps chosen by the core and publishes its status.
@Observable
@MainActor
final class BrowserCloudSyncController {
    // MARK: - Static Variables

    static let launchDelay: Duration = .seconds(2)
    static let defaultRefreshCooldown: Duration = .seconds(60)
    static let defaultUploadCoalesceDelay: Duration = .zero

    // MARK: - Variables

    let containerIdentifier: String?
    private(set) var status: CloudSyncStatus
    /// Rotates whenever the active conflict or enablement changes to reject stale confirmations.
    private(set) var reconciliationToken = UUID()

    var isEnabled: Bool {
        get { status.isEnabled }
        set {
            guard newValue != status.isEnabled else { return }
            if !newValue {
                accountGeneration += 1
                reconciliationToken = UUID()
            }
            let steps = advance(SetCloudSyncEnabled(isEnabled: newValue))
            Task { await take(steps) }
        }
    }

    var conflict: CloudContentComparison? { status.conflict }
    var localErrorDescription: String? {
        core.state.syncStagingFailure.map { String(localized: $0.title) } ?? core.state.storageFailureDescription
    }

    @ObservationIgnored private let core: OhmKernel
    @ObservationIgnored private let legacyState: BrowserLegacyCloudSyncState?
    @ObservationIgnored private let remoteService: (any BrowserCloudSyncRemoteService)?
    @ObservationIgnored private let transportFactory: (any BrowserCloudSyncTransportFactory)?
    @ObservationIgnored private let retryDelay: Duration
    @ObservationIgnored private let refreshCooldown: Duration
    @ObservationIgnored private let uploadCoalesceDelay: Duration
    @ObservationIgnored private let accountCheckDeadline: Duration
    @ObservationIgnored private var transport: (any BrowserCloudSyncTransport)?
    @ObservationIgnored private var comparedRecords: [SyncRecord] = []
    @ObservationIgnored private var comparedGeneration = 0
    @ObservationIgnored private var startTask: Task<Void, Never>?
    @ObservationIgnored private var retryTask: Task<Void, Never>?
    @ObservationIgnored private var uploadCoalesceTask: Task<Void, Never>?
    @ObservationIgnored private var lastRefreshAt: ContinuousClock.Instant?
    @ObservationIgnored private var retryCount = 0
    @ObservationIgnored private var accountObservation: (any NSObjectProtocol)?
    @ObservationIgnored private var isTransportStateOpen = false
    /// Bumped on disable or account change so in-flight snapshots never cross accounts.
    @ObservationIgnored private var accountGeneration = 0
    @ObservationIgnored private var latestAttempt: Int64 = 0

    // MARK: - Initializers

    init(
        core: OhmKernel, configuration: BrowserCloudSyncConfiguration?,
        legacyState: BrowserLegacyCloudSyncState? = nil, remoteService: (any BrowserCloudSyncRemoteService)?,
        transportFactory: (any BrowserCloudSyncTransportFactory)?, retryDelay: Duration = .seconds(30),
        refreshCooldown: Duration = BrowserCloudSyncController.defaultRefreshCooldown,
        uploadCoalesceDelay: Duration = BrowserCloudSyncController.defaultUploadCoalesceDelay,
        accountCheckDeadline: Duration = .seconds(10)
    ) {
        self.core = core
        self.legacyState = legacyState
        self.remoteService = remoteService
        self.transportFactory = transportFactory
        self.retryDelay = retryDelay
        self.refreshCooldown = refreshCooldown
        self.uploadCoalesceDelay = uploadCoalesceDelay
        self.accountCheckDeadline = accountCheckDeadline
        containerIdentifier = configuration?.containerIdentifier
        let configure = ConfigureCloudSync(
            canReachCloud: configuration != nil && remoteService != nil && transportFactory != nil)
        guard let advanced = ((try? core.send(configure)) ?? []).compactMap(\.cloudSyncAdvanced).last else {
            preconditionFailure("The core answered no iCloud sync status.")
        }
        status = advanced.status
        if status.phase == .ready { retryCount = 0 }
    }

    // MARK: - Actions - Requests

    func start() async {
        if let startTask {
            await startTask.value
            return
        }
        let task = Task { [weak self] in
            guard let self else { return }
            await self.resetAndRun(StartCloudSync())
        }
        startTask = task
        await task.value
        startTask = nil
    }

    /// Waits for the active `StartCloudSync` cycle (or runs one if idle and not
    /// ready) and reports whether iCloud restored data, was empty, or was out of
    /// reach.
    func restoreFromCloud() async -> BrowserCloudRestoreOutcome {
        guard status.isEnabled, status.problem != .notConfigured, status.problem != .entitlementMissing else {
            return .unavailable
        }
        if let startTask {
            await startTask.value
        } else if status.phase != .ready {
            await start()
        }
        guard status.isEnabled, status.account == .available,
            status.problem != .notConfigured, status.problem != .entitlementMissing,
            status.failureMessage == nil,
            status.phase != .failed, status.phase != .waitingForAccount
        else { return .unavailable }
        let seedGone = core.state.workspaces.values.first { $0.kind == .persistent }?.isDisposableSeed == false
        let sawCloudRecords = (status.observedCloudRecords ?? 0) > 0 || status.lastFetchedRecords > 0
        if seedGone || sawCloudRecords || status.phase == .needsReconciliation { return .restored }
        return .empty
    }

    func refresh() async {
        if let lastRefreshAt, lastRefreshAt.duration(to: .now) < refreshCooldown { return }
        if uploadCoalesceTask != nil {
            uploadCoalesceTask?.cancel()
            uploadCoalesceTask = nil
            await resetAndRun(NotifyCloudLocalChanges())
        }
        lastRefreshAt = .now
        await resetAndRun(RequestCloudSync())
    }
    func localChangesDidStage() async {
        guard uploadCoalesceDelay > .zero else {
            await resetAndRun(NotifyCloudLocalChanges())
            return
        }
        guard uploadCoalesceTask == nil else { return }
        let delay = uploadCoalesceDelay
        uploadCoalesceTask = Task { [weak self] in
            do { try await Task.sleep(for: delay) } catch { return }
            guard let self, !Task.isCancelled else { return }
            self.uploadCoalesceTask = nil
            await self.resetAndRun(NotifyCloudLocalChanges())
        }
    }
    func flushPendingUploads() async {
        guard uploadCoalesceTask != nil else { return }
        uploadCoalesceTask?.cancel()
        uploadCoalesceTask = nil
        await resetAndRun(NotifyCloudLocalChanges())
    }
    func resolveUsingThisDevice(matching token: UUID? = nil) async { await resolve(usesCloud: false, matching: token) }
    func resolveUsingICloud(matching token: UUID? = nil) async { await resolve(usesCloud: true, matching: token) }

    private func resetAndRun(_ intent: some CloudSyncControlIntent) async {
        retryCount = 0
        await run(intent)
    }
    private func resolve(usesCloud: Bool, matching token: UUID?) async {
        if let token, !(token == reconciliationToken && conflict != nil && status.isEnabled) { return }
        await run(ChooseCloudCopy(usesCloud: usesCloud))
    }
    func observeAccountChanges(named name: Notification.Name, center: NotificationCenter = .default) {
        guard accountObservation == nil else { return }
        accountObservation = center.addObserver(forName: name, object: nil, queue: nil) { [weak self] _ in
            Task { @MainActor in await self?.accountAvailabilityDidChange() }
        }
    }
    func accountAvailabilityDidChange() async {
        accountGeneration += 1
        reconciliationToken = UUID()
        await resetAndRun(ObserveCloudAccountAvailability())
    }

    // MARK: - Actions - Steps

    private func run(_ intent: some CloudSyncControlIntent) async { await take(advance(intent)) }
    private func take(_ steps: [CloudSyncStep]) async {
        var pending = steps
        while !pending.isEmpty {
            let step = pending.removeFirst()
            pending.insert(contentsOf: await step.kind.take(step, on: self), at: 0)
        }
    }
    private func reporting<Report: CloudSyncControlIntent>(
        _ step: CloudSyncStep, _ work: (inout Int?) async throws -> Report
    ) async -> [CloudSyncStep] {
        var observed: Int?
        do { return advance(try await work(&observed)) } catch { return failed(step, error, observed: observed) }
    }
    private func failed(_ step: CloudSyncStep, _ error: any Error, observed: Int?) -> [CloudSyncStep] {
        let message = remoteService?.message(for: error) ?? error.localizedDescription
        return advance(
            CloudStepFailed(attempt: step.attempt, step: step.kind, message: message, observedCloudRecords: observed))
    }
    private func report(_ status: BrowserCloudSyncStatus, attempt: Int64) async {
        switch status {
        case .stopped: await reportTransport(.stopped, attempt: attempt)
        case .syncing: await reportTransport(.syncing, attempt: attempt)
        case .idle: await reportTransport(.idle, attempt: attempt)
        case .pausedForAccountConfirmation: await reportTransport(.pausedForAccountConfirmation, attempt: attempt)
        case .failed(let message): await reportTransport(.failed, attempt: attempt, message: message)
        }
    }
    private func report(_ activity: BrowserCloudSyncActivity, attempt: Int64) async {
        switch activity {
        case .fetched(let count): await reportTransport(.fetched, attempt: attempt, count: count)
        case .uploaded(let count): await reportTransport(.uploaded, attempt: attempt, count: count)
        case .accountChanged: await reportTransport(.accountChanged, attempt: attempt)
        case .skippedRecords(let count, let update):
            await reportTransport(.skippedRecords, attempt: attempt, count: count, requiresAppUpdate: update)
        case .cloudDataRemoved: await reportTransport(.cloudDataRemoved, attempt: attempt)
        }
    }
    private func reportTransport(
        _ report: CloudTransportReport, attempt: Int64, message: String? = nil, count: Int = 0,
        requiresAppUpdate: Bool = false
    ) async {
        await run(
            CloudTransportReported(
                attempt: attempt, report: report, message: message, recordCount: count,
                requiresAppUpdate: requiresAppUpdate))
    }

    // MARK: - Actions - Core

    private func advance(_ intent: some CloudSyncControlIntent) -> [CloudSyncStep] {
        guard let advanced = (try? core.send(intent))?.compactMap(\.cloudSyncAdvanced).first else { return [] }
        let previousConflict = status.conflict
        let previousEnabled = status.isEnabled
        status = advanced.status
        if status.phase == .ready { retryCount = 0 }
        latestAttempt = advanced.steps.reduce(latestAttempt) { max($0, $1.attempt) }
        if status.conflict != previousConflict || status.isEnabled != previousEnabled { reconciliationToken = UUID() }
        return advanced.steps
    }

    private func remote() throws -> any BrowserCloudSyncRemoteService {
        guard let remoteService else { throw BrowserCloudSyncError.remoteChangeNotApplied("No remote service.") }
        return remoteService
    }
    private func onCore<T: Sendable>(_ work: @escaping @Sendable (OhmKernel) async throws -> T) async throws -> T {
        let core = core
        return try await Task.detached(priority: .utility) { try await work(core) }.value
    }
    private func openTransportState() async throws {
        guard !isTransportStateOpen else { return }
        let legacy = try core.query(CloudTransport()).isAdopted ? nil : legacyState?.read()
        let open = OpenCloudTransport(recordSchema: BrowserCloudRecordCodec.transportVersion, legacy: legacy)
        try await onCore { _ = try $0.transport(open) }
        isTransportStateOpen = true
    }
    private func compare(with cloud: [SyncRecord]) async throws -> CloudContentComparison {
        try await onCore {
            await $0.settleSync()
            return try $0.query(CloudComparison(cloud: cloud))
        }
    }
    private func deliver(_ intent: some CloudSyncIntent) async throws {
        try await onCore { _ = try $0.deliver(intent) }
    }
}

// MARK: - CloudSyncStepPerformer

extension BrowserCloudSyncController: CloudSyncStepPerformer {
    func checkEntitlement(_ step: CloudSyncStep) async -> [CloudSyncStep] {
        let granted = await remoteService?.hasRequiredEntitlement() ?? false
        return advance(CloudEntitlementChecked(attempt: step.attempt, granted: granted))
    }

    func checkAccount(_ step: CloudSyncStep) async -> [CloudSyncStep] {
        await reporting(step) { _ in
            try await self.openTransportState()
            let check = BrowserCloudAccountCheck(remote: try self.remote(), deadline: self.accountCheckDeadline)
            return CloudAccountChecked(attempt: step.attempt, state: try await check.state())
        }
    }

    func replaceSeed(_ step: CloudSyncStep) async -> [CloudSyncStep] {
        let message = String(localized: "iCloud account changed before replacing local seed.")
        return await withCurrentSnapshot(step, staleMessage: message) { records in
            try await self.deliver(ReplaceSeedWithCloudRecords(records: records))
            BrowserSearchCatalog.restore(into: self.core)
            return CloudSeedReplaced(attempt: step.attempt, cloudRecords: records.count)
        }
    }

    func compareContent(_ step: CloudSyncStep) async -> [CloudSyncStep] {
        let capturedGeneration = accountGeneration
        return await reporting(step) { observed in
            let records = try await self.remote().loadSnapshot()
            observed = records.count
            self.comparedRecords = records
            self.comparedGeneration = capturedGeneration
            let comparison = try await self.compare(with: records)
            return CloudContentCompared(attempt: step.attempt, cloudRecords: records.count, comparison: comparison)
        }
    }

    func takeCloudContent(_ step: CloudSyncStep) async -> [CloudSyncStep] {
        let records = comparedRecords
        let capturedGeneration = comparedGeneration
        comparedRecords = []
        guard isCurrent(step, generation: capturedGeneration) else {
            return staleStep(
                step, observed: records.count,
                message: String(localized: "iCloud account changed before applying cloud content."))
        }
        return await reporting(step) { _ in
            try await self.deliver(ReplaceWithCloudRecords(records: records))
            return CloudContentTaken(attempt: step.attempt)
        }
    }

    func applyChosenCopy(_ step: CloudSyncStep) async -> [CloudSyncStep] {
        let message = String(localized: "iCloud account changed before applying your choice.")
        return await withCurrentSnapshot(step, staleMessage: message) { records in
            if step.usesCloud {
                try await self.deliver(ReplaceWithCloudRecords(records: records))
            } else {
                try await self.deliver(OverwriteCloud(records: records))
            }
            return CloudCopyApplied(attempt: step.attempt, usesCloud: step.usesCloud, cloudRecords: records.count)
        }
    }

    private func withCurrentSnapshot<Report: CloudSyncControlIntent>(
        _ step: CloudSyncStep, staleMessage: String, apply: ([SyncRecord]) async throws -> Report
    ) async -> [CloudSyncStep] {
        let capturedGeneration = accountGeneration
        var observed: Int?
        do {
            let records = try await remote().loadSnapshot()
            observed = records.count
            guard isCurrent(step, generation: capturedGeneration) else {
                return staleStep(step, observed: observed, message: staleMessage)
            }
            return advance(try await apply(records))
        } catch {
            return failed(step, error, observed: observed)
        }
    }

    private func isCurrent(_ step: CloudSyncStep, generation: Int) -> Bool {
        generation == accountGeneration && step.attempt >= latestAttempt && status.isEnabled
    }

    private func staleStep(_ step: CloudSyncStep, observed: Int?, message: String) -> [CloudSyncStep] {
        advance(
            CloudStepFailed(attempt: step.attempt, step: step.kind, message: message, observedCloudRecords: observed))
    }

    func startTransport(_ step: CloudSyncStep) async -> [CloudSyncStep] {
        let attempt = step.attempt
        let created: any BrowserCloudSyncTransport
        do {
            guard let transportFactory else { throw BrowserCloudSyncError.remoteChangeNotApplied("No transport.") }
            created = try transportFactory.makeTransport(
                statusHandler: { [weak self] status in await self?.report(status, attempt: attempt) },
                activityHandler: { [weak self] activity in await self?.report(activity, attempt: attempt) })
        } catch {
            return failed(step, error, observed: nil)
        }
        transport = created
        await created.start()
        let next = advance(CloudTransportStarted(attempt: attempt))
        if next.contains(where: { $0.kind == .discardStartedTransport }) { await created.stop() }
        return next.filter { $0.kind != .discardStartedTransport }
    }

    func discardStartedTransport(_ step: CloudSyncStep) async -> [CloudSyncStep] { [] }
    func stopTransport(_ step: CloudSyncStep) async -> [CloudSyncStep] {
        uploadCoalesceTask?.cancel()
        uploadCoalesceTask = nil
        let previous = transport
        transport = nil
        await previous?.stop()
        return []
    }
    func syncTransport(_ step: CloudSyncStep) async -> [CloudSyncStep] {
        lastRefreshAt = .now
        return await reporting(step) { _ in
            try await self.transport?.syncNow()
            return CloudTransportSynced(attempt: step.attempt, localChangesUnsaved: self.localErrorDescription != nil)
        }
    }
    func pullTransport(_ step: CloudSyncStep) async -> [CloudSyncStep] {
        await reporting(step) { _ in
            let count = try await self.transport?.pullFromICloud() ?? 0
            return CloudTransportPulled(
                attempt: step.attempt, cloudRecords: count, localChangesUnsaved: self.localErrorDescription != nil)
        }
    }
    func notifyTransport(_ step: CloudSyncStep) async -> [CloudSyncStep] {
        await transport?.notifyLocalChanges()
        return []
    }
    func scheduleRetry(_ step: CloudSyncStep) async -> [CloudSyncStep] {
        let delay = retryDelay * (1 << min(retryCount, 5))
        retryCount += 1
        retryTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            if !Task.isCancelled { await self?.run(RetryCloudSync()) }
        }
        return []
    }
    func cancelRetry(_ step: CloudSyncStep) async -> [CloudSyncStep] {
        retryTask?.cancel()
        retryTask = nil
        retryCount = 0
        return []
    }
    func restartAfterAccountChange(_ step: CloudSyncStep) async -> [CloudSyncStep] {
        Task { [weak self] in await self?.run(RestartCloudSyncAfterAccountChange()) }
        return []
    }
}
