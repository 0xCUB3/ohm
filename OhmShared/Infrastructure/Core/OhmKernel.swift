import Foundation
import Observation
import OhmKernelABI
import Synchronization

// MARK: - Types

/// Holds the answer the core hands `ohm_engine_ask`'s callback, borrowed for the call.
final class EngineAnswer {
    var bytes: [UInt8]?
}

/// The app's one connection to the core's typed application API.
///
/// `send` runs an intent and applies its changes to `state` before returning. `query` may be
/// called from any thread. Changes the core starts itself arrive through a payload-free wake
/// that drains them at most once per main-queue turn.
@MainActor
@Observable
final class OhmKernel {
    // MARK: - Types

    /// Weakly retains subscribers for one kind of core event while their owner lives.
    @MainActor
    final class Followers<Event> {
        private struct Follower {
            weak var owner: AnyObject?
            let handler: @MainActor (Event) -> Void
        }

        private var followers: [Follower] = []

        func follow(_ owner: AnyObject, _ handler: @escaping @MainActor (Event) -> Void) {
            followers.removeAll { $0.owner == nil }
            followers.append(Follower(owner: owner, handler: handler))
        }

        func send(_ events: [Event]) {
            followers.removeAll { $0.owner == nil }
            let alive = followers
            for event in events { for follower in alive { follower.handler(event) } }
        }
    }

    // MARK: - Variables

    let state = CoreState()
    @ObservationIgnored private(set) lazy var engines = Engines(core: self)
    let storageDirectory: URL?
    @ObservationIgnored var storageFailureHandler: ((StorageFailure) -> Void)? {
        didSet { wake.setStorageFailureHandler(storageFailureHandler) }
    }
    @ObservationIgnored var syncJournalChangeHandler: (() -> Void)?
    @ObservationIgnored var platformSettingsHandler: (([PlatformSettingValue]) -> Void)?
    @ObservationIgnored nonisolated let handle: UInt64
    @ObservationIgnored private let wake = CoreWakeRelay()
    private let changeFollowers = Followers<[Change]>()
    private let appearanceFollowers = Followers<DeviceAppearance>()
    @ObservationIgnored var saveWaiters: [(revision: Int64, continuation: CheckedContinuation<Void, Never>)] = []
    private let cloudDeliveryFollowers = Followers<Void>()
    private let sitePermissionFollowers = Followers<SitePermissionsChanged>()
    private let siteZoomFollowers = Followers<SiteZoomChanged>()
    private let notificationAccessFollowers = Followers<Void>()
    private let promptFollowers = Followers<any CorePromptChange>()
    private let downloadFollowers = Followers<DownloadState>()
    private let downloadStartFollowers = Followers<DownloadStarted>()
    private let unloadFollowers = Followers<PageUnloaded>()
    private let putAwayFollowers = Followers<TabPagePutAway>()
    private let rehostFollowers = Followers<PageRehosted>()
    private let adoptionFollowers = Followers<OfferedPageAdopted>()
    private let broughtForwardFollowers = Followers<WindowBroughtForward>()
    private let windowAdoptionFollowers = Followers<OfferedWindowAdopted>()
    private let transientCloseFollowers = Followers<TransientPageClosed>()
    private let providerSignInFollowers = Followers<SignedInWithProvider>()
    @ObservationIgnored private var closeWaiters: [UUID: @MainActor (Bool) -> Void] = [:]
    @ObservationIgnored private(set) var isQuitting = false
    @ObservationIgnored private var dataDeletionWaiters: [UUID: @MainActor (Bool) -> Void] = [:]
    @ObservationIgnored private var websiteDataWaiters: [UUID: @MainActor (WebsiteDataRead?) -> Void] = [:]
    #if DEBUG || OHM_TEST_FIXTURES
        @ObservationIgnored var batchApplied: (([Change]) -> Void)?
    #endif

    // MARK: - Initializers

    convenience init() {
        do {
            try self.init(configuration: AppConfiguration(storageDirectory: nil))
        } catch {
            preconditionFailure("A memory-only core refused to open: \(error). Rebuild the core.")
        }
    }

    init(configuration: AppConfiguration) throws(Rejection) {
        var writer = WireWriter()
        configuration.encode(into: &writer)
        var handle: UInt64 = 0
        var refusal = ohm_buffer_t()
        let status = CoreCodec.fingerprint.withUnsafeBufferPointer { fp in
            writer.bytes.withUnsafeBufferPointer { s in
                ohm_app_create(fp.baseAddress, fp.count, s.baseAddress, s.count, &handle, &refusal)
            }
        }
        defer { ohm_buffer_free(&refusal) }
        try Self.check(status, refusal: refusal, "create the core")
        self.handle = handle
        storageDirectory = configuration.storageDirectory.map { URL(fileURLWithPath: $0, isDirectory: true) }
        wake.core = self
        state.favicons.takePageImage = { [weak self] in self?.engines.takeIcon(of: $0) }
        let installed = ohm_app_set_wake(handle, relayCoreWake, Unmanaged.passUnretained(wake).toOpaque())
        guard installed == OHM_OK else { Self.buildBug(installed, "set its wake callback") }
        state.enginePreferences = try query(GetEnginePreferences())
        state.filterLists = try query(GetFilterLists())
        state.blockingSites = try query(GetSiteContentBlocking())
        let catalog = SettingsCatalog()
        state.settingsCatalog = try query(catalog)
        follow(catalog, owner: self) { [weak self] in
            guard let self, let refreshed = try? self.query(catalog), refreshed != self.state.settingsCatalog
            else { return }
            self.state.settingsCatalog = refreshed
        }
    }

    deinit {
        // Keep the wake callback live through `ohm_app_destroy` so final `StorageFailed` events drain.
        wake.beginDestroy(handle: handle)
        ohm_app_destroy(handle)
        wake.finishDestroy()
    }

    // MARK: - Actions - Intents

    @discardableResult
    func send(_ intent: some Intent) throws(Rejection) -> [Change] {
        let changes = try dispatch(intent)
        apply(changes)
        return changes
    }

    // MARK: - Actions - Closing

    func prepareToClose(
        _ request: some CloseRequest, refused: (@MainActor (Rejection) -> Void)? = nil,
        completion: @escaping @MainActor (Bool) -> Void
    ) {
        let quits = request.quits
        if quits { isQuitting = true }
        closeWaiters[request.requestID] = { [weak self] allowed in
            if quits, !allowed { self?.isQuitting = false }
            completion(allowed)
        }
        do {
            try send(request)
        } catch {
            let waiter = closeWaiters.removeValue(forKey: request.requestID)
            guard let refused else {
                waiter?(false)
                return
            }
            if quits { isQuitting = false }
            refused(error)
        }
    }

    func deleteData(_ request: some DataDeletionRequest, onRefused: ((Rejection) -> Void)? = nil) async -> Bool {
        await awaitRequest(
            request, id: request.requestID, waiters: \.dataDeletionWaiters, fallback: false, onRefused: onRefused)
    }

    func readWebsiteData(_ request: ReadWebsiteData) async -> WebsiteDataRead? {
        await awaitRequest(request, id: request.requestID, waiters: \.websiteDataWaiters, fallback: nil)
    }

    private func awaitRequest<T: Sendable>(
        _ request: some Intent, id: UUID,
        waiters: ReferenceWritableKeyPath<OhmKernel, [UUID: @MainActor (T) -> Void]>,
        fallback: T, onRefused: ((Rejection) -> Void)? = nil
    ) async -> T {
        await withCheckedContinuation { continuation in
            self[keyPath: waiters][id] = { continuation.resume(returning: $0) }
            do {
                try send(request)
            } catch {
                if let rejection = error as? Rejection { onRefused?(rejection) }
                self[keyPath: waiters].removeValue(forKey: id)?(fallback)
            }
        }
    }

    // MARK: - Actions - Cloud sync

    @discardableResult
    nonisolated func deliver(_ intent: some CloudSyncIntent) throws(Rejection) -> [Change] {
        let receipts = try dispatch(intent)
        DispatchQueue.main.async { [self] in MainActor.assumeIsolated { cloudIntentDelivered() } }
        return receipts
    }

    @discardableResult
    nonisolated func transport(_ intent: some CloudTransportIntent) throws(Rejection) -> [Change] {
        try dispatch(intent)
    }

    nonisolated func settleSync() async {
        await Task.detached(priority: .utility) { [handle] in
            let status = ohm_app_settle_sync(handle)
            guard status == OHM_OK else { Self.buildBug(status, "settle its sync stages") }
        }.value
    }

    func followCloudDeliveries(_ owner: AnyObject, _ handler: @escaping @MainActor () -> Void) {
        cloudDeliveryFollowers.follow(owner, handler)
    }

    private func cloudIntentDelivered() { cloudDeliveryFollowers.send([()]) }

    // MARK: - Actions - Queries

    nonisolated func query<Question: Query>(_ query: Question) throws(Rejection) -> Question.Answer {
        var writer = WireWriter()
        query.encodeQuery(into: &writer)
        return try call(ohm_app_query, writer, "answer \(Question.self)") {
            Self.decodeAnswer(Question.self, from: &$0)
        }
    }

    /// Answers a stateless query without a core instance.
    nonisolated static func answer<Question: Query>(_ query: Question) throws(Rejection) -> Question.Answer {
        var writer = WireWriter()
        query.encodeQuery(into: &writer)
        var buffer = ohm_buffer_t()
        let status = CoreCodec.fingerprint.withUnsafeBufferPointer { fingerprint in
            writer.bytes.withUnsafeBufferPointer {
                ohm_core_answer(fingerprint.baseAddress, fingerprint.count, $0.baseAddress, $0.count, &buffer)
            }
        }
        defer { ohm_buffer_free(&buffer) }
        try check(status, refusal: buffer, "answer \(Question.self) without a core")
        return WireReader.withBorrowedBytes(buffer.bytes, count: buffer.length) {
            decodeAnswer(Question.self, from: &$0)
        }
    }

    nonisolated private static func decodeAnswer<Question: Query>(
        _ question: Question.Type, from reader: inout WireReader
    ) -> Question.Answer {
        decode(from: &reader, "answer to \(Question.self)") { try Question.decodeAnswer(from: &$0) }
    }

    // MARK: - Actions - Changes

    func follow<Question: Query>(
        _ question: Question, owner: AnyObject, refresh: @escaping @MainActor () -> Void
    ) {
        changeFollowers.follow(owner) { changes in
            if changes.contains(where: question.isRefreshed(by:)) { refresh() }
        }
    }

    @discardableResult
    func drain() -> [Change] {
        var buffer = ohm_buffer_t()
        let status = ohm_app_drain(handle, &buffer)
        defer { ohm_buffer_free(&buffer) }
        guard status == OHM_OK else { Self.buildBug(status, "drain its changes") }
        let changes = WireReader.withBorrowedBytes(buffer.bytes, count: buffer.length) {
            Self.decodeChanges(from: &$0, "its own work")
        }
        apply(changes)
        resumeSaveWaiters()
        return changes
    }

    private func apply(_ changes: [Change]) {
        var batch = CoreChangeBatch()
        for change in changes { change.apply(to: self, in: &batch) }
        state.finishBatch()
        if batch.notificationAccessChanged { notificationAccessFollowers.send([()]) }
        if !batch.pageRecords.isEmpty { engines.recordsApplied(batch.pageRecords) }
        if !batch.permissionChanges.isEmpty { sitePermissionFollowers.send(batch.permissionChanges) }
        if !batch.siteZoomChanges.isEmpty { siteZoomFollowers.send(batch.siteZoomChanges) }
        if !batch.prompts.isEmpty { promptFollowers.send(batch.prompts) }
        if !batch.downloads.isEmpty { downloadFollowers.send(batch.downloads) }
        if !batch.startedDownloads.isEmpty { downloadStartFollowers.send(batch.startedDownloads) }
        if !batch.unloadedPages.isEmpty { unloadFollowers.send(batch.unloadedPages) }
        if !batch.putAwayPages.isEmpty { putAwayFollowers.send(batch.putAwayPages) }
        // Rehost on the new engine before notifying followers.
        if !batch.movedPages.isEmpty { engines.pagesMoved(batch.movedPages) }
        if !batch.rehostedPages.isEmpty { rehostFollowers.send(batch.rehostedPages) }
        if !batch.adoptedPages.isEmpty { adoptionFollowers.send(batch.adoptedPages) }
        if !batch.broughtForward.isEmpty { broughtForwardFollowers.send(batch.broughtForward) }
        if !batch.adoptedWindows.isEmpty { windowAdoptionFollowers.send(batch.adoptedWindows) }
        if !batch.closedTransientPages.isEmpty { transientCloseFollowers.send(batch.closedTransientPages) }
        if !batch.providerSignIns.isEmpty { providerSignInFollowers.send(batch.providerSignIns) }
        if let appearance = batch.deviceAppearance { appearanceFollowers.send([appearance]) }
        if !changes.isEmpty { changeFollowers.send([changes]) }
        #if DEBUG || OHM_TEST_FIXTURES
            batchApplied?(changes)
        #endif
        // Resolve waiters last so they may send follow-up intents.
        for ready in batch.closesReady { closeWaiters.removeValue(forKey: ready.requestID)?(ready.allowed) }
        for deleted in batch.dataDeleted {
            dataDeletionWaiters.removeValue(forKey: deleted.requestID)?(deleted.deleted)
        }
        for read in batch.websiteDataRead { websiteDataWaiters.removeValue(forKey: read.requestID)?(read) }
    }

    func followSitePermissions(_ owner: AnyObject, _ handler: @escaping @MainActor (SitePermissionsChanged) -> Void) {
        sitePermissionFollowers.follow(owner, handler)
    }

    func followSiteZoom(_ owner: AnyObject, _ handler: @escaping @MainActor (SiteZoomChanged) -> Void) {
        siteZoomFollowers.follow(owner, handler)
    }

    func followNotificationAccess(_ owner: AnyObject, _ handler: @escaping @MainActor () -> Void) {
        notificationAccessFollowers.follow(owner) { _ in handler() }
    }

    func followPrompts(_ host: some CorePromptHost) {
        promptFollowers.follow(host) { [weak host] prompt in
            guard let host else { return }
            prompt.present(on: host)
        }
    }

    func followDownloads(_ owner: AnyObject, _ handler: @escaping @MainActor (DownloadState) -> Void) {
        downloadFollowers.follow(owner, handler)
    }

    func followStartedDownloads(_ owner: AnyObject, _ handler: @escaping @MainActor (DownloadStarted) -> Void) {
        downloadStartFollowers.follow(owner, handler)
    }

    func followUnloadedPages(_ owner: AnyObject, _ handler: @escaping @MainActor (PageUnloaded) -> Void) {
        unloadFollowers.follow(owner, handler)
    }

    func followPutAwayPages(_ owner: AnyObject, _ handler: @escaping @MainActor (TabPagePutAway) -> Void) {
        putAwayFollowers.follow(owner, handler)
    }

    func followRehostedPages(_ owner: AnyObject, _ handler: @escaping @MainActor (PageRehosted) -> Void) {
        rehostFollowers.follow(owner, handler)
    }

    func followProviderSignIns(_ owner: AnyObject, _ handler: @escaping @MainActor (SignedInWithProvider) -> Void) {
        providerSignInFollowers.follow(owner, handler)
    }

    func followAdoptedPages(_ owner: AnyObject, _ handler: @escaping @MainActor (OfferedPageAdopted) -> Void) {
        adoptionFollowers.follow(owner, handler)
    }

    func followAdoptedWindows(_ owner: AnyObject, _ handler: @escaping @MainActor (OfferedWindowAdopted) -> Void) {
        windowAdoptionFollowers.follow(owner, handler)
    }

    func followClosedTransientPages(
        _ owner: AnyObject, _ handler: @escaping @MainActor (TransientPageClosed) -> Void
    ) {
        transientCloseFollowers.follow(owner, handler)
    }

    func followWindowsBroughtForward(
        _ owner: AnyObject, _ handler: @escaping @MainActor (WindowBroughtForward) -> Void
    ) {
        broughtForwardFollowers.follow(owner, handler)
    }

    func endTurn() {
        let status = ohm_app_end_turn(handle)
        guard status == OHM_OK else { Self.buildBug(status, "end the main queue's turn") }
    }

    nonisolated fileprivate static func decodeChanges(
        from reader: inout WireReader, _ source: @autoclosure () -> String
    ) -> [Change] {
        decode(from: &reader, "changes for \(source())") { reader in
            let count = try reader.readCount()
            var decoded: [Change] = []
            decoded.reserveCapacity(count)
            for _ in 0..<count { decoded.append(try Change(from: &reader)) }
            return decoded
        }
    }

    // MARK: - Actions - Boundary

    private typealias Entry = (UInt64, UnsafePointer<UInt8>?, Int, UnsafeMutablePointer<ohm_buffer_t>?) ->
        ohm_status_t

    nonisolated private func dispatch(_ intent: some Intent) throws(Rejection) -> [Change] {
        var writer = WireWriter()
        intent.encodeIntent(into: &writer)
        return try call(ohm_app_dispatch, writer, "send \(type(of: intent))") {
            Self.decodeChanges(from: &$0, "\(type(of: intent))")
        }
    }

    nonisolated private func call<Result>(
        _ entry: Entry, _ writer: WireWriter, _ action: @autoclosure () -> String, decode: (inout WireReader) -> Result
    ) throws(Rejection) -> Result {
        var buffer = ohm_buffer_t()
        let status = writer.bytes.withUnsafeBufferPointer { entry(handle, $0.baseAddress, $0.count, &buffer) }
        defer { ohm_buffer_free(&buffer) }
        try Self.check(status, refusal: buffer, action())
        return WireReader.withBorrowedBytes(buffer.bytes, count: buffer.length, decode: decode)
    }

    nonisolated private static func check(
        _ status: ohm_status_t, refusal buffer: ohm_buffer_t, _ action: @autoclosure () -> String
    ) throws(Rejection) {
        switch status {
        case OHM_OK: return
        case OHM_REJECTED: throw rejection(in: buffer)
        default: buildBug(status, action())
        }
    }

    nonisolated private static func decode<T>(
        from reader: inout WireReader, _ label: @autoclosure () -> String, _ body: (inout WireReader) throws -> T
    ) -> T {
        do {
            let value = try body(&reader)
            try reader.finish()
            return value
        } catch {
            preconditionFailure("The core's \(label()) do not decode (\(error)). Rebuild the core.")
        }
    }

    nonisolated static func rejection(in buffer: ohm_buffer_t) -> Rejection {
        WireReader.withBorrowedBytes(buffer.bytes, count: buffer.length) { reader in
            decode(from: &reader, "rejection") { try Rejection(from: &$0) }
        }
    }

    nonisolated static func buildBug(_ status: ohm_status_t, _ action: String) -> Never {
        let names = [
            OHM_INVALID_MESSAGE: "INVALID_MESSAGE", OHM_INVALID_HANDLE: "INVALID_HANDLE",
            OHM_VERSION_MISMATCH: "VERSION_MISMATCH", OHM_INTERNAL_ERROR: "INTERNAL_ERROR",
            OHM_INVALID_ARGUMENT: "INVALID_ARGUMENT", OHM_LIMIT_EXCEEDED: "LIMIT_EXCEEDED",
        ]
        let name = names[status] ?? "status \(status)"
        preconditionFailure(
            "The core could not \(action): \(name). The app and its core were built from different contracts; rebuild both."
        )
    }
}

/// Coalesces core wakes onto one main-queue drain and relays final teardown failures.
private final class CoreWakeRelay: Sendable {
    nonisolated(unsafe) weak var core: OhmKernel?
    private let isScheduled = Atomic<Bool>(false)
    private let stateLock = NSLock()
    nonisolated(unsafe) private var destroyHandle: UInt64 = 0
    nonisolated(unsafe) private var storageFailureHandler: ((StorageFailure) -> Void)?
    nonisolated(unsafe) private var pendingTeardownFailures: [StorageFailure] = []

    func setStorageFailureHandler(_ handler: ((StorageFailure) -> Void)?) {
        stateLock.withLock { storageFailureHandler = handler }
    }

    func beginDestroy(handle: UInt64) {
        stateLock.withLock { destroyHandle = handle }
        drainFinalChanges(handle: handle)
    }

    func finishDestroy() {
        let (handler, failures) = stateLock.withLock { () -> (((StorageFailure) -> Void)?, [StorageFailure]) in
            let current = (storageFailureHandler, pendingTeardownFailures)
            (destroyHandle, storageFailureHandler, pendingTeardownFailures) = (0, nil, [])
            return current
        }
        guard let handler, !failures.isEmpty else { return }
        nonisolated(unsafe) let callback = handler
        let deliver: @Sendable () -> Void = { MainActor.assumeIsolated { for f in failures { callback(f) } } }
        if Thread.isMainThread { deliver() } else { DispatchQueue.main.sync(execute: deliver) }
    }

    func schedule() {
        let teardownHandle = stateLock.withLock { destroyHandle }
        if teardownHandle != 0 {
            drainFinalChanges(handle: teardownHandle)
            return
        }
        guard !isScheduled.exchange(true, ordering: .acquiringAndReleasing) else { return }
        DispatchQueue.main.async { [self] in
            isScheduled.store(false, ordering: .releasing)
            guard stateLock.withLock({ destroyHandle == 0 }) else { return }
            MainActor.assumeIsolated {
                core?.drain()
                core?.endTurn()
            }
        }
    }

    private func drainFinalChanges(handle: UInt64) {
        var buffer = ohm_buffer_t()
        let status = ohm_app_drain(handle, &buffer)
        defer { ohm_buffer_free(&buffer) }
        guard status == OHM_OK else { return }
        let changes = WireReader.withBorrowedBytes(buffer.bytes, count: buffer.length) {
            OhmKernel.decodeChanges(from: &$0, "final teardown")
        }
        let failures = changes.compactMap(\.storageFailed?.reason)
        guard !failures.isEmpty else { return }
        stateLock.withLock { pendingTeardownFailures.append(contentsOf: failures) }
    }
}

private func relayCoreWake(_ context: UnsafeMutableRawPointer?) {
    guard let context else { return }
    Unmanaged<CoreWakeRelay>.fromOpaque(context).takeUnretainedValue().schedule()
}
