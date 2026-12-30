import CloudKit
import Foundation

/// Runs CloudKit's `CKSyncEngine` over the core's sync journal and transport state, off the main thread.
actor BrowserCloudSyncEngine {
    typealias StatusHandler = @Sendable (BrowserCloudSyncStatus) async -> Void
    typealias ActivityHandler = @Sendable (BrowserCloudSyncActivity) async -> Void

    private let database: @Sendable () -> CKDatabase
    private let core: OhmKernel
    private let codec: BrowserCloudRecordCodec
    private let uploadQueries: BrowserCloudUploadSource.Queries
    private let automaticallySync: Bool
    private let statusHandler: StatusHandler?
    private let activityHandler: ActivityHandler?
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()
    private var transport: CloudTransportState
    private var engine: CKSyncEngine?
    private var eventFailureDescription: String?
    private var isPullingSnapshot = false
    private var isStopped = false
    private(set) var status: BrowserCloudSyncStatus = .stopped

    private var canMakeUploadBatch: Bool {
        !isStopped && !transport.awaitsAccountDecision && !transport.requiresFullPull && !isPullingSnapshot
    }

    init(
        database: @autoclosure @escaping @Sendable () -> CKDatabase, core: OhmKernel, automaticallySync: Bool = true,
        uploadQueries: BrowserCloudUploadSource.Queries? = nil,
        statusHandler: StatusHandler? = nil, activityHandler: ActivityHandler? = nil
    ) throws {
        try self.init(
            database: database, codec: BrowserCloudRecordCodec(), core: core, uploadQueries: uploadQueries,
            automaticallySync: automaticallySync, statusHandler: statusHandler, activityHandler: activityHandler)
    }

    init(
        configuration: BrowserCloudSyncConfiguration, core: OhmKernel, automaticallySync: Bool = true,
        statusHandler: StatusHandler? = nil, activityHandler: ActivityHandler? = nil
    ) throws {
        try self.init(
            database: { CKContainer(identifier: configuration.containerIdentifier).privateCloudDatabase },
            codec: BrowserCloudRecordCodec(zoneName: configuration.zoneName), core: core,
            automaticallySync: automaticallySync, statusHandler: statusHandler, activityHandler: activityHandler)
    }

    private init(
        database: @escaping @Sendable () -> CKDatabase, codec: BrowserCloudRecordCodec, core: OhmKernel,
        uploadQueries: BrowserCloudUploadSource.Queries? = nil, automaticallySync: Bool, statusHandler: StatusHandler?,
        activityHandler: ActivityHandler?
    ) throws {
        (self.codec, self.database, self.core, self.automaticallySync) = (codec, database, core, automaticallySync)
        (self.statusHandler, self.activityHandler) = (statusHandler, activityHandler)
        self.uploadQueries = uploadQueries ?? .init(core: core)
        transport = try core.query(CloudTransport())
        if transport.awaitsAccountDecision { status = .pausedForAccountConfirmation }
    }

    func start() async {
        isStopped = false
        guard !transport.awaitsAccountDecision else { return await updateStatus(.pausedForAccountConfirmation) }
        do { try await send(SettleCloudOverwrite()) } catch { return await recordFailure(error) }
        guard !isStopped else { return }
        let syncEngine = initializedEngine()
        if transport.requiresFullPull {
            do { _ = try await pullFromICloud() } catch { return }
        }
        if transport.engineState == nil {
            syncEngine.state.add(pendingDatabaseChanges: codec.zones.map { .saveZone($0) })
        }
        guard await enqueueLocalChanges(on: syncEngine) else { return }
        // Start fetches and sends once so missed pushes and held-back saves catch up.
        try? await exchange(on: syncEngine)
    }

    func stop() async {
        isStopped = true
        status = .stopped
        await engine?.cancelOperations()
        engine = nil
    }

    func notifyLocalChanges() async {
        guard !isStopped, !transport.awaitsAccountDecision else { return }
        await enqueueLocalChanges(on: initializedEngine())
    }

    func syncNow() async throws {
        guard !isStopped else { throw CancellationError() }
        guard !transport.awaitsAccountDecision else { return await updateStatus(.pausedForAccountConfirmation) }
        try await exchange(on: initializedEngine())
    }

    private func exchange(on syncEngine: CKSyncEngine) async throws {
        eventFailureDescription = nil
        try await runSync {
            if transport.requiresFullPull { _ = try await pullFromICloud() }
            try await syncEngine.fetchChanges(.init(scope: .zoneIDs(codec.zoneIDs)))
            guard !isStopped else { throw CancellationError() }
            guard !transport.awaitsAccountDecision else { return await updateStatus(.pausedForAccountConfirmation) }
            try throwIfEventFailed()
            guard !transport.requiresFullPull else {
                throw remoteError(String(localized: "Pull from iCloud to recover an incomplete download."))
            }
            await enqueueLocalChanges(on: syncEngine)
            guard !isStopped else { throw CancellationError() }
            guard !transport.awaitsAccountDecision else { return await updateStatus(.pausedForAccountConfirmation) }
            try throwIfEventFailed()
            try await syncEngine.sendChanges(.init(scope: .zoneIDs(codec.zoneIDs)))
            guard !isStopped else { throw CancellationError() }
            try throwIfEventFailed()
        }
    }

    func pullFromICloud() async throws -> Int {
        guard !isStopped, !transport.awaitsAccountDecision, !isPullingSnapshot else {
            throw remoteError(String(localized: "Sync is paused."))
        }
        isPullingSnapshot = true
        defer { isPullingSnapshot = false }
        return try await runSync {
            let snapshot = try await BrowserCloudSnapshotLoader(database: database(), codec: codec).load()
            guard snapshot.unreadable == 0 else {
                throw remoteError(
                    String(
                        localized: "Some iCloud records could not be read. Update Ohm on all devices and try again."))
            }
            guard !isStopped, !transport.awaitsAccountDecision else {
                throw remoteError(String(localized: "The iCloud account changed during the download."))
            }
            try await mergeDownloadedRecords(snapshot.records, isFullSnapshot: true)
            guard !transport.requiresFullPull else {
                throw remoteError(String(localized: "Some incoming changes still need to be recovered."))
            }
            eventFailureDescription = nil
            isPullingSnapshot = false
            let syncEngine = initializedEngine()
            await enqueueLocalChanges(on: syncEngine)
            try throwIfEventFailed()
            await activityHandler?(.fetched(recordCount: snapshot.records.count))
            guard !isStopped, !transport.awaitsAccountDecision else { throw CancellationError() }
            try await syncEngine.sendChanges(.init(scope: .zoneIDs(codec.zoneIDs)))
            try throwIfEventFailed()
            return snapshot.records.count
        }
    }

    private func runSync<T>(_ body: () async throws -> T) async throws -> T {
        await updateStatus(.syncing)
        do {
            let result = try await body()
            if status == .syncing { await updateStatus(.idle) }
            return result
        } catch {
            if !isStopped && !transport.awaitsAccountDecision { await updateStatus(.failed(Self.describe(error))) }
            throw error
        }
    }

    @discardableResult
    func mergeDownloadedRecords(
        _ records: [SyncRecord], isFullSnapshot: Bool = false
    ) async throws -> SyncRecordsSkipped? {
        let merge = try await beginMerge()
        let receipts: [Change]
        do {
            receipts =
                isFullSnapshot
                ? try await deliver(MergeCloudSnapshot(records: records))
                : try await deliver(MergeSyncRecords(records: records))
            guard !isStopped, !transport.awaitsAccountDecision else {
                throw remoteError(String(localized: "Sync stopped while applying downloaded content."))
            }
        } catch {
            _ = try? await send(FinishCloudMerge(mergeID: merge, succeeded: false, fullSnapshot: isFullSnapshot))
            throw error
        }
        try await send(FinishCloudMerge(mergeID: merge, succeeded: true, fullSnapshot: isFullSnapshot))
        return CloudTransportReceipts(receipts).skipped
    }

    func process(_ event: CKSyncEngine.Event, syncEngine: CKSyncEngine) async {
        guard !isStopped else { return }
        do {
            switch event {
            case .stateUpdate(let event):
                try await send(SaveCloudEngineState(serialization: encoder.encode(event.stateSerialization)))
            case .accountChange(let event):
                if try await handleAccountChange(event) { await activityHandler?(.accountChanged) }
            case .fetchedRecordZoneChanges(let event):
                try await handleFetchedRecordZoneChanges(event, syncEngine: syncEngine)
            case .fetchedDatabaseChanges(let event):
                try await handleFetchedDatabaseChanges(event, syncEngine: syncEngine)
            case .sentRecordZoneChanges(let event):
                try await handleSentRecordZoneChanges(event, syncEngine: syncEngine)
            case .didSendChanges:
                if status == .idle { await updateStatus(.idle) }
            case .willFetchChanges, .willFetchRecordZoneChanges, .didFetchRecordZoneChanges, .didFetchChanges,
                .willSendChanges, .sentDatabaseChanges:
                break
            @unknown default: break
            }
        } catch {
            await recordFailure(error)
        }
    }

    func nextFetchChangesOptions(
        _ context: CKSyncEngine.FetchChangesContext, syncEngine: CKSyncEngine
    ) async -> CKSyncEngine.FetchChangesOptions {
        var options = context.options
        options.scope = .zoneIDs(codec.zoneIDs.filter(options.scope.contains))
        return options
    }

    func makeRecordZoneChangeBatch(
        _ context: CKSyncEngine.SendChangesContext, syncEngine: CKSyncEngine
    ) async -> CKSyncEngine.RecordZoneChangeBatch? {
        guard canMakeUploadBatch else { return nil }
        let changes = syncEngine.state.pendingRecordZoneChanges.filter {
            switch $0 {
            case .saveRecord(let id), .deleteRecord(let id):
                codec.contains(id.zoneID) && context.options.scope.contains($0)
            @unknown default: false
            }
        }
        guard !changes.isEmpty else { return nil }
        let saves = changes.compactMap { if case .saveRecord(let id) = $0 { id } else { nil } }
        guard let (source, fields) = await prepareUploads(for: saves) else { return nil }
        let batch = BrowserCloudUploadBatch(codec: codec, systemFields: fields, syncEngine: syncEngine)
        let result = await CKSyncEngine.RecordZoneChangeBatch(pendingChanges: changes) { recordID in
            await self.upload(for: recordID, from: source)?.record(for: recordID, in: batch)
        }
        guard await !source.failed, canMakeUploadBatch else { return nil }
        return result
    }

    func prepareUploads(for saves: [CKRecord.ID]) async -> (BrowserCloudUploadSource, [String: CloudRecordFields])? {
        await core.settleSync()
        guard canMakeUploadBatch else { return nil }
        let source = BrowserCloudUploadSource(queries: uploadQueries, codec: codec, saves: saves)
        do {
            let fields = try await source.prepare()
            guard canMakeUploadBatch else { return nil }
            return (source, fields)
        } catch {
            await recordFailure(error)
            return nil
        }
    }

    func upload(for id: CKRecord.ID, from source: BrowserCloudUploadSource) async -> (any BrowserCloudUpload)? {
        guard canMakeUploadBatch else { return nil }
        do {
            let upload = try await source.upload(for: id)
            return canMakeUploadBatch ? upload : nil
        } catch {
            await recordFailure(error)
            return nil
        }
    }

    private func initializedEngine() -> CKSyncEngine {
        if let engine { return engine }
        var config = CKSyncEngine.Configuration(
            database: database(),
            stateSerialization: transport.engineState.flatMap {
                try? decoder.decode(CKSyncEngine.State.Serialization.self, from: $0)
            },
            delegate: self)
        config.automaticallySync = automaticallySync
        let result = CKSyncEngine(config)
        engine = result
        return result
    }

    @discardableResult
    private func enqueueLocalChanges(on syncEngine: CKSyncEngine) async -> Bool {
        guard let pending = await pendingUploads(), !isStopped, !transport.awaitsAccountDecision else { return false }
        var changes: [CKSyncEngine.PendingRecordZoneChange] = []
        changes.reserveCapacity(pending.records.count + pending.removals.count)
        for record in pending.records { changes.append(.saveRecord(codec.recordID(for: record))) }
        for removal in pending.removals { changes.append(.deleteRecord(codec.recordID(for: removal))) }
        syncEngine.state.add(pendingRecordZoneChanges: changes)
        return true
    }

    func pendingUploads() async -> PendingUploadList? {
        await core.settleSync()
        guard !isStopped, !transport.awaitsAccountDecision else { return nil }
        do {
            return try uploadQueries.pending(PendingUploads())
        } catch {
            await recordFailure(error)
            return nil
        }
    }

    private func recordFailure(_ error: any Error) async {
        guard !isStopped, !transport.awaitsAccountDecision else { return }
        let message = Self.describe(error)
        eventFailureDescription = message
        await updateStatus(.failed(message))
    }

    @discardableResult
    private func deliver(_ intent: some CloudSyncIntent) async throws -> [Change] {
        let core = core
        return try await Task.detached(priority: .utility) { try core.deliver(intent) }.value
    }

    @discardableResult
    private func send(_ intent: some CloudTransportIntent) async throws -> CloudTransportReceipts {
        let core = core
        let noted = CloudTransportReceipts(
            try await Task.detached(priority: .utility) { try core.transport(intent) }.value)
        if let state = noted.transport { transport = state }
        return noted
    }

    private func beginMerge() async throws -> Int64 {
        guard let merge = try await send(BeginCloudMerge()).mergeID else {
            preconditionFailure("The core began a merge without naming it.")
        }
        return merge
    }

    private func record(_ changes: inout CloudFieldChanges) async throws {
        guard !changes.isEmpty else { return }
        try await send(RecordCloudFields(updated: Array(changes.updated.values), removed: Array(changes.removed)))
        changes = CloudFieldChanges()
    }

    private func remoteError(_ message: String) -> BrowserCloudSyncError { .remoteChangeNotApplied(message) }
    func throwIfEventFailed() throws { if let failure = eventFailureDescription { throw remoteError(failure) } }

    private static func describe(_ error: any Error) -> String {
        (error as? Rejection)?.explanation ?? error.localizedDescription
    }

    private func handleFetchedRecordZoneChanges(
        _ event: CKSyncEngine.Event.FetchedRecordZoneChanges, syncEngine: CKSyncEngine
    ) async throws {
        guard !transport.awaitsAccountDecision else { return }
        // Read each record independently so one unreadable payload cannot forfeit the whole batch.
        var records: [SyncRecord] = []
        var (unreadable, fromNewerBuild) = (0, 0)
        var fields = CloudFieldChanges()
        for modification in event.modifications where codec.contains(modification.record.recordID.zoneID) {
            fields.update(with: modification.record)
            if let record = codec.syncRecord(from: modification.record) {
                records.append(record)
            } else {
                unreadable += 1
            }
        }
        try await record(&fields)
        if !records.isEmpty {
            let merging = transport.overwritesCloud ? records.filter(\.kind.isSetting) : records
            if !merging.isEmpty, let skipped = try await mergeDownloadedRecords(merging) {
                unreadable += skipped.unreadable
                fromNewerBuild += skipped.fromNewerBuild
            }
            await enqueueLocalChanges(on: syncEngine)
            let applied = records.count - unreadable - fromNewerBuild
            if !transport.requiresFullPull, applied > 0 { await activityHandler?(.fetched(recordCount: applied)) }
        }
        if unreadable + fromNewerBuild > 0 {
            await activityHandler?(
                .skippedRecords(count: unreadable + fromNewerBuild, requiresAppUpdate: fromNewerBuild > 0))
        }
        for deletion in event.deletions where codec.contains(deletion.recordID.zoneID) {
            fields.remove(recordName: deletion.recordID.recordName)
            if codec.reference(for: deletion.recordID) != nil {
                syncEngine.state.add(pendingRecordZoneChanges: [.saveRecord(deletion.recordID)])
            }
        }
        try await record(&fields)
    }

    private func handleFetchedDatabaseChanges(
        _ event: CKSyncEngine.Event.FetchedDatabaseChanges, syncEngine: CKSyncEngine
    ) async throws {
        guard !transport.awaitsAccountDecision,
            let deletion = event.deletions.first(where: { $0.zoneID == codec.recordZoneID })
        else { return }
        let loss = Self.loss(afterZoneDeletion: deletion.reason)
        try await send(ForgetCloudZone(loss: loss))
        if loss.restoresLocalRecords {
            syncEngine.state.add(pendingDatabaseChanges: codec.zones.map { .saveZone($0) })
            await enqueueLocalChanges(on: syncEngine)
        } else {
            await activityHandler?(.cloudDataRemoved)
        }
    }

    static func loss(afterZoneDeletion reason: CKDatabase.DatabaseChange.Deletion.Reason) -> CloudZoneLoss {
        switch reason {
        case .encryptedDataReset: .encryptedDataReset
        case .purged: .purged
        case .deleted: .deleted
        @unknown default: .deleted
        }
    }

    private func handleSentRecordZoneChanges(
        _ event: CKSyncEngine.Event.SentRecordZoneChanges, syncEngine: CKSyncEngine
    ) async throws {
        var uploaded: [UploadedRecord] = []
        var fields = CloudFieldChanges()
        for record in event.savedRecords where codec.contains(record.recordID.zoneID) {
            fields.update(with: record)
            if let saved = codec.uploadedRecord(record) { uploaded.append(saved) }
        }
        var removed = event.deletedRecordIDs.compactMap(codec.reference(for:))
        var failedDeletes: [CKError] = []
        for (id, error) in event.failedRecordDeletes where codec.contains(id.zoneID) {
            switch error.code {
            case .unknownItem:
                if let reference = codec.reference(for: id) { removed.append(reference) }
            case .networkFailure, .networkUnavailable, .zoneBusy, .serviceUnavailable, .notAuthenticated,
                .operationCancelled, .requestRateLimited, .accountTemporarilyUnavailable, .zoneNotFound:
                break
            default:
                failedDeletes.append(error)
            }
        }
        if !uploaded.isEmpty || !removed.isEmpty {
            try await deliver(AcknowledgeUploads(records: uploaded, removed: removed))
            if !transport.requiresFullPull {
                await activityHandler?(.uploaded(recordCount: uploaded.count + removed.count))
            }
        }
        for error in failedDeletes { await recordFailure(error) }
        for failure in event.failedRecordSaves {
            let recordID = failure.record.recordID
            guard codec.contains(recordID.zoneID) else { continue }
            switch failure.error.code {
            case .serverRecordChanged:
                guard let serverRecord = failure.error.serverRecord else { break }
                fields.update(with: serverRecord)
                if transport.overwritesCloud, codec.reference(for: recordID)?.kind.isSetting != true {
                    syncEngine.state.add(pendingRecordZoneChanges: [.saveRecord(recordID)])
                    continue
                }
                let merged = codec.syncRecord(from: serverRecord)
                try await record(&fields)
                let skipped: SyncRecordsSkipped? =
                    if let merged {
                        try await mergeDownloadedRecords([merged])
                    } else {
                        SyncRecordsSkipped(unreadable: 1, fromNewerBuild: 0)
                    }
                if let skipped, skipped.unreadable + skipped.fromNewerBuild > 0 {
                    syncEngine.state.remove(pendingRecordZoneChanges: [.saveRecord(recordID)])
                    await activityHandler?(.skippedRecords(count: 1, requiresAppUpdate: skipped.fromNewerBuild > 0))
                    continue
                }
                await enqueueLocalChanges(on: syncEngine)
            case .zoneNotFound, .unknownItem:
                fields.remove(recordName: recordID.recordName)
                if failure.error.code == .zoneNotFound {
                    syncEngine.state.add(pendingDatabaseChanges: [.saveZone(CKRecordZone(zoneID: recordID.zoneID))])
                }
                syncEngine.state.add(pendingRecordZoneChanges: [.saveRecord(recordID)])
            case .networkFailure, .networkUnavailable, .zoneBusy, .serviceUnavailable, .notAuthenticated,
                .operationCancelled, .requestRateLimited, .accountTemporarilyUnavailable:
                break
            default:
                await recordFailure(failure.error)
            }
        }
        try await record(&fields)
        if transport.overwritesCloud { try await send(SettleCloudOverwrite()) }
    }

    private func handleAccountChange(_ event: CKSyncEngine.Event.AccountChange) async throws -> Bool {
        let transition: CloudAccountTransition =
            switch event.changeType {
            case .switchAccounts: .switchAccounts
            case .signOut: .signOut
            case .signIn: .signIn
            @unknown default: .unknown
            }
        try await send(ObserveCloudAccountChange(transition: transition))
        guard transport.awaitsAccountDecision else { return false }
        status = .pausedForAccountConfirmation
        return true
    }

    private func updateStatus(_ newStatus: BrowserCloudSyncStatus) async {
        status = newStatus
        await statusHandler?(newStatus)
    }
}

/// Server fields collected across a CloudKit event to persist in one intent.
struct CloudFieldChanges {
    // MARK: - Variables

    private(set) var updated: [String: CloudRecordFields] = [:]
    private(set) var removed: Set<String> = []
    var isEmpty: Bool { updated.isEmpty && removed.isEmpty }

    // MARK: - Actions - Changes

    mutating func update(with record: CKRecord) {
        let fields = CloudRecordFields(record: record)
        removed.remove(fields.recordName)
        updated[fields.recordName] = fields
    }

    mutating func remove(recordName: String) {
        updated.removeValue(forKey: recordName)
        removed.insert(recordName)
    }
}
