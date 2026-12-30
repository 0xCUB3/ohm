import Dispatch
import Foundation
import OhmPageProbe

/// The pages an agent explores out of the person's sight: each has the profile, Space and engine of the tab it copies,
/// and no window, tab or history of its own. The core keeps them from asking the person anything or opening windows,
/// and they play nothing aloud.
@MainActor
final class OhmHiddenCopies {
    // MARK: - Types

    private struct Copy {
        let lease: BrowserTransientPageLease
        /// What it was opened with, before any redirect.
        let address: URL
        let openedAt: Date
        var lastUsedAt: Date
    }

    // MARK: - Static Variables

    private static let maximumCopies = 3
    private static let idleLifetime: TimeInterval = 90
    private static let expiryCheckInterval: Duration = .seconds(30)
    private static let liveInstances = NSHashTable<OhmHiddenCopies>.weakObjects()
    private static var pressureSource: (any DispatchSourceMemoryPressure)?

    // MARK: - Variables

    private var copies: [UUID: Copy] = [:]
    private var expiryTask: Task<Void, Never>?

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

    /// Opens `url` in `space` through `pool`, on the engine of `source` when it copies a page. Nil when the core
    /// refuses the Space a page, as it does a locked one.
    func open(_ url: URL, in space: SpaceModel, pool: BrowserPagePool, like source: BrowserPage?) -> UUID? {
        expireIdle()
        while copies.count >= Self.maximumCopies, let oldest = oldestUsedID { close(oldest) }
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
        let now = Date.now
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
        for id in ids { close(id) }
    }

    private var oldestUsedID: UUID? {
        copies.min { $0.value.lastUsedAt < $1.value.lastUsedAt }?.key
    }

    private func relieveWarningPressure() {
        expireIdle()
        while copies.count > 1, let oldest = oldestUsedID { close(oldest) }
    }

    private func expireIdle(at now: Date = .now) {
        let expired = copies.compactMap { id, copy in
            now.timeIntervalSince(copy.lastUsedAt) >= Self.idleLifetime ? id : nil
        }
        for id in expired { close(id) }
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
