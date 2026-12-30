import Dispatch
import Foundation
import OhmPageProbe

/// The pages an agent explores out of the person's sight: each has the profile, Space and engine of the tab it copies,
/// and no window, tab or history of its own. The core keeps them from asking the person anything or opening windows,
/// and they play nothing aloud.
@MainActor
final class OhmHiddenCopies {
    // MARK: - Types

    /// FIFO concurrency gate bounding simultaneous WebView boots/loads across all agent bridges.
    @MainActor
    final class LoadGate {
        private struct Waiter {
            let id: UUID
            let continuation: CheckedContinuation<Bool, Never>
        }

        private let limit: Int
        private var active = 0
        private var waiters: [Waiter] = []

        init(limit: Int) { self.limit = max(1, limit) }

        func withSlot<T>(_ body: () async throws -> T) async throws -> T {
            try await acquire()
            defer { release() }
            return try await body()
        }

        private func acquire() async throws {
            try Task.checkCancellation()
            if active < limit {
                active += 1
                return
            }
            let id = UUID()
            let granted = await withTaskCancellationHandler {
                await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
                    if Task.isCancelled {
                        continuation.resume(returning: false)
                        return
                    }
                    waiters.append(Waiter(id: id, continuation: continuation))
                }
            } onCancel: {
                Task { @MainActor [weak self] in
                    self?.cancelWaiter(id)
                }
            }
            guard granted else { throw CancellationError() }
            if Task.isCancelled {
                release()
                throw CancellationError()
            }
        }

        private func cancelWaiter(_ id: UUID) {
            guard let index = waiters.firstIndex(where: { $0.id == id }) else { return }
            let waiter = waiters.remove(at: index)
            waiter.continuation.resume(returning: false)
        }

        private func release() {
            if !waiters.isEmpty {
                let next = waiters.removeFirst()
                next.continuation.resume(returning: true)
                return
            }
            active = max(0, active - 1)
        }
    }

    private struct Copy {
        let lease: BrowserTransientPageLease
        /// What it was opened with, before any redirect.
        let address: URL
        let openedAt: Date
        var lastUsedAt: Date
    }

    // MARK: - Static Variables

    private static let maximumCopies = 3
    private static let globalMaximumCopies = 12
    private static let idleLifetime: TimeInterval = 90
    private static let expiryCheckInterval: Duration = .seconds(30)
    static let loadGate = LoadGate(limit: 4)
    private static let liveInstances = NSHashTable<OhmHiddenCopies>.weakObjects()
    private static var pressureSource: (any DispatchSourceMemoryPressure)?

    // MARK: - Variables

    private var copies: [UUID: Copy] = [:]
    private var inFlightCounts: [UUID: Int] = [:]
    private var expiryTask: Task<Void, Never>?
    /// Invoked when an idle copy is evicted by a cap or timer so its owning bridge drops observations and outlines.
    var onEvict: (@MainActor (UUID) -> Void)?

    // MARK: - Initializers

    init() {
        Self.liveInstances.add(self)
        Self.startPressureMonitorIfNeeded()
    }

    private static func startPressureMonitorIfNeeded() {
        guard pressureSource == nil else { return }
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
        source.setEventHandler {
            MainActor.assumeIsolated {
                guard let source = Self.pressureSource else { return }
                let event = source.data
                if event.contains(.critical) {
                    for instance in liveInstances.allObjects { instance.closeAll() }
                } else if event.contains(.warning) {
                    for instance in liveInstances.allObjects { instance.relieveWarningPressure() }
                }
            }
        }
        pressureSource = source
        source.resume()
    }

    // MARK: - Actions - Copies

    /// The copies open now, oldest first.
    var ids: [UUID] { copies.sorted { $0.value.openedAt < $1.value.openedAt }.map(\.key) }

    /// Keeps copy `id` open until `endUse(_:)`. A tab that is no copy needs no keeping.
    func beginUse(_ id: UUID) {
        guard copies[id] != nil else { return }
        inFlightCounts[id, default: 0] += 1
    }

    func endUse(_ id: UUID) {
        guard let count = inFlightCounts[id] else { return }
        if count <= 1 {
            inFlightCounts.removeValue(forKey: id)
            while copies.count > Self.maximumCopies, let oldest = oldestEvictableID { evict(oldest) }
            Self.evictGlobalOverflowIfNeeded(leavingRoomFor: 0)
        } else {
            inFlightCounts[id] = count - 1
        }
    }

    private func isInUse(_ id: UUID) -> Bool {
        inFlightCounts[id, default: 0] > 0
    }

    private func evict(_ id: UUID) {
        onEvict?(id)
        if copies[id] != nil { close(id) }
    }

    /// Opens `url` in `space` through `pool`, on the engine of `source` when it copies a page. Nil when the core
    /// refuses the Space a page, as it does a locked one.
    func open(_ url: URL, in space: SpaceModel, pool: BrowserPagePool, like source: BrowserPage?) -> UUID? {
        let now = Date.now
        for instance in Self.liveInstances.allObjects { instance.expireIdle(at: now) }
        while copies.count >= Self.maximumCopies, let oldest = oldestEvictableID { evict(oldest) }
        guard copies.count < Self.maximumCopies else { return nil }
        Self.evictGlobalOverflowIfNeeded(leavingRoomFor: 1)
        guard Self.totalLiveCopies < Self.globalMaximumCopies else { return nil }
        guard
            let lease = pool.makeTransientPageLease(
                url: url, in: space, presentation: .hidden, opener: source?.corePage.id),
            let page = lease.page
        else { return nil }
        page.externalSchemeCoordinator.isAllowed = false
        page.allowsDownloads = false
        // Before its document starts, so nothing in it is ever heard.
        page.runAtDocumentStart(PageMediaScript.silenceScript)
        let id = UUID()
        copies[id] = Copy(lease: lease, address: url, openedAt: now, lastUsedAt: now)
        scheduleExpiryIfNeeded()
        return id
    }

    func page(_ id: UUID) -> BrowserPage? {
        guard var copy = copies[id] else { return nil }
        copy.lastUsedAt = .now
        copies[id] = copy
        return copy.lease.page
    }

    func address(_ id: UUID) -> URL? { copies[id]?.address }

    func spaceID(_ id: UUID) -> UUID? { copies[id]?.lease.spaceID }

    @discardableResult
    func close(_ id: UUID) -> Bool {
        inFlightCounts.removeValue(forKey: id)
        guard let copy = copies.removeValue(forKey: id) else { return false }
        copy.lease.release()
        if copies.isEmpty {
            expiryTask?.cancel()
            expiryTask = nil
        }
        return true
    }

    func closeAll() {
        expiryTask?.cancel()
        expiryTask = nil
        inFlightCounts.removeAll()
        for id in ids { evict(id) }
    }

    private var oldestEvictableID: UUID? {
        copies.filter { !isInUse($0.key) }.min { $0.value.lastUsedAt < $1.value.lastUsedAt }?.key
    }

    private static func evictGlobalOverflowIfNeeded(leavingRoomFor incoming: Int) {
        let target = max(0, globalMaximumCopies - incoming)
        while totalLiveCopies > target {
            var victim: (instance: OhmHiddenCopies, id: UUID, lastUsedAt: Date)?
            for instance in liveInstances.allObjects {
                for (id, copy) in instance.copies where !instance.isInUse(id) {
                    if victim == nil || copy.lastUsedAt < victim!.lastUsedAt {
                        victim = (instance, id, copy.lastUsedAt)
                    }
                }
            }
            guard let victim else { break }
            victim.instance.evict(victim.id)
        }
    }

    private static var totalLiveCopies: Int {
        liveInstances.allObjects.reduce(0) { $0 + $1.copies.count }
    }

    private func relieveWarningPressure() {
        expireIdle()
        while copies.count > 1, let oldest = oldestEvictableID { evict(oldest) }
    }

    private func expireIdle(at now: Date = .now) {
        let expired = copies.compactMap { id, copy in
            !isInUse(id) && now.timeIntervalSince(copy.lastUsedAt) >= Self.idleLifetime ? id : nil
        }
        for id in expired { evict(id) }
    }

    private func scheduleExpiryIfNeeded() {
        guard expiryTask == nil, !copies.isEmpty else { return }
        expiryTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: Self.expiryCheckInterval)
                guard !Task.isCancelled, let self else { return }
                self.expireIdle()
                if self.copies.isEmpty {
                    self.expiryTask = nil
                    return
                }
            }
        }
    }
}
