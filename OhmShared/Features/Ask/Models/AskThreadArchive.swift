import Foundation
import Observation

/// Manages per-thread archive I/O, bounded cold turn caching, and single-flight off-main hydration.
@Observable
@MainActor
final class AskThreadArchive {
    // MARK: - Types

    enum SyncReadOutcome: Sendable {
        case loaded([BrowserAskTurn])
        case deferredToAsync
        case failed
    }

    private struct InFlightHydration {
        let token: UUID
        let generation: UInt64
        var hydrateInPlace: Bool
        var task: Task<Void, Never>?
    }

    // MARK: - Static Variables

    /// Dedicated concurrent read queue so atomic per-thread reads never stall behind queued archive writes.
    nonisolated private static let readQueue = DispatchQueue(
        label: "ohm.ask-thread-archive.read", qos: .userInitiated, attributes: .concurrent)

    // MARK: - Variables

    /// Thread IDs currently hydrating from disk off the main actor.
    private(set) var hydratingThreadIDs: Set<UUID> = []

    @ObservationIgnored private var inFlightHydrations: [UUID: InFlightHydration] = [:]
    @ObservationIgnored private var generations: [UUID: UInt64] = [:]
    @ObservationIgnored private var coldReadCache: [UUID: [BrowserAskTurn]] = [:]
    @ObservationIgnored private var failedThreadIDs: Set<UUID> = []
    @ObservationIgnored private var hoverPrefetchTask: Task<Void, Never>?

    // MARK: - Actions - State

    func hasFailed(_ id: UUID) -> Bool { failedThreadIDs.contains(id) }

    func markFailed(_ id: UUID) { failedThreadIDs.insert(id) }

    func clearFailure(_ id: UUID) { failedThreadIDs.remove(id) }

    func hasCachedTurns(_ id: UUID) -> Bool { coldReadCache[id] != nil }

    func cachedTurns(for id: UUID) -> [BrowserAskTurn]? { coldReadCache[id] }

    func isHydrating(_ id: UUID) -> Bool { hydratingThreadIDs.contains(id) }

    func cacheTurns(_ turns: [BrowserAskTurn], for id: UUID) { coldReadCache[id] = turns }

    func removeCachedTurns(for id: UUID) { coldReadCache.removeValue(forKey: id) }

    func removeAllCachedTurns() { coldReadCache.removeAll() }

    // MARK: - Actions - Hydration

    /// Schedules a debounced hover prefetch (80 ms) before reading a cold thread off the main actor.
    func scheduleHoverPrefetch(
        for id: UUID,
        delay: Duration = .milliseconds(80),
        action: @escaping @MainActor () -> Void
    ) {
        cancelHoverPrefetch()
        hoverPrefetchTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self else { return }
            self.hoverPrefetchTask = nil
            action()
        }
    }

    func cancelHoverPrefetch() {
        hoverPrefetchTask?.cancel()
        hoverPrefetchTask = nil
    }

    /// Starts or coalesces an off-main single-flight read for thread `id`.
    /// Stale results are rejected if `invalidate(_:)` or `forget(_:)` ran while the read was in flight.
    func requestHydration(
        for id: UUID,
        from url: URL,
        hydrateInPlace: Bool,
        isStillEligible: @escaping @MainActor () -> Bool,
        onLoaded: @escaping @MainActor ([BrowserAskTurn], _ hydrateInPlace: Bool) -> Void
    ) {
        if var existing = inFlightHydrations[id] {
            if hydrateInPlace && !existing.hydrateInPlace {
                existing.hydrateInPlace = true
                inFlightHydrations[id] = existing
            }
            return
        }
        let token = UUID()
        let generation = generations[id, default: 0]
        inFlightHydrations[id] = InFlightHydration(
            token: token, generation: generation, hydrateInPlace: hydrateInPlace, task: nil)
        hydratingThreadIDs.insert(id)

        let queue = OhmLocalArchiveQueue.hasPending(url) ? OhmLocalArchiveQueue.queue : Self.readQueue
        let task = Task { [weak self] in
            let result: Result<[BrowserAskTurn], Error> = await withCheckedContinuation { continuation in
                queue.async {
                    let loaded = Result { try Self.readChecked(BrowserAskThread.self, from: url).turns }
                    continuation.resume(returning: loaded)
                }
            }
            guard let self else { return }
            self.finishHydration(
                id: id, token: token, generation: generation, result: result,
                isStillEligible: isStillEligible, onLoaded: onLoaded)
        }
        if inFlightHydrations[id]?.token == token {
            inFlightHydrations[id]?.task = task
        } else {
            task.cancel()
        }
    }

    /// Reads cold turns synchronously for callers that must mutate or inspect full content immediately.
    /// Avoids stalling behind `OhmLocalArchiveQueue.queue` when the file has no queued write.
    func readTurnsSync(from url: URL, id: UUID, waitForPendingWrite: Bool) -> SyncReadOutcome {
        if let cached = coldReadCache[id] { return .loaded(cached) }
        let result: Result<[BrowserAskTurn], Error>
        if OhmLocalArchiveQueue.hasPending(url) {
            if waitForPendingWrite {
                result = OhmLocalArchiveQueue.queue.sync {
                    Result { try Self.readChecked(BrowserAskThread.self, from: url).turns }
                }
            } else {
                return .deferredToAsync
            }
        } else {
            result = Result { try Self.readChecked(BrowserAskThread.self, from: url).turns }
        }
        switch result {
        case .success(let turns):
            failedThreadIDs.remove(id)
            coldReadCache[id] = turns
            return .loaded(turns)
        case .failure:
            failedThreadIDs.insert(id)
            return .failed
        }
    }

    // MARK: - Actions - Disk Helpers

    /// Resolves symlinks and checks directory existence off the main actor.
    nonisolated static func resolveFolders(_ paths: [String]) async -> (
        resolved: [String: String], available: [String: Bool]
    ) {
        await Task.detached(priority: .utility) {
            var resolved: [String: String] = [:]
            var available: [String: Bool] = [:]
            let fm = FileManager.default
            for path in paths {
                guard path.hasPrefix("/") else {
                    available[path] = false
                    continue
                }
                let whole = URL(filePath: path).resolvingSymlinksInPath().path
                resolved[path] = whole
                var isDirectory: ObjCBool = false
                let exists = fm.fileExists(atPath: whole, isDirectory: &isDirectory) && isDirectory.boolValue
                available[whole] = exists
                if whole != path { available[path] = exists }
            }
            return (resolved, available)
        }.value
    }

    nonisolated static func writeChecked<Value: Encodable>(_ value: Value, to url: URL) throws {
        let encoded = try OhmLocalArchiveQueue.encoder.encode(value)
        let data = OhmLocalArchiveQueue.redactJSONStrings(encoded)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }

    nonisolated static func readChecked<Value: Decodable>(_ type: Value.Type, from url: URL) throws -> Value {
        let data = try Data(contentsOf: url)
        return try OhmLocalArchiveQueue.decoder.decode(type, from: data)
    }

    // MARK: - Mutators

    /// Rejects any in-flight hydration result for `id` (e.g., after content mutation or remote replacement).
    func invalidate(_ id: UUID) {
        generations[id, default: 0] &+= 1
        if let entry = inFlightHydrations.removeValue(forKey: id) {
            entry.task?.cancel()
            hydratingThreadIDs.remove(id)
        }
    }

    func forget(_ id: UUID) {
        invalidate(id)
        coldReadCache.removeValue(forKey: id)
        failedThreadIDs.remove(id)
    }

    private func finishHydration(
        id: UUID,
        token: UUID,
        generation: UInt64,
        result: Result<[BrowserAskTurn], Error>,
        isStillEligible: @escaping @MainActor () -> Bool,
        onLoaded: @escaping @MainActor ([BrowserAskTurn], _ hydrateInPlace: Bool) -> Void
    ) {
        guard let current = inFlightHydrations[id], current.token == token else { return }
        inFlightHydrations.removeValue(forKey: id)
        hydratingThreadIDs.remove(id)
        guard generations[id, default: 0] == generation, isStillEligible() else { return }
        switch result {
        case .success(let turns):
            failedThreadIDs.remove(id)
            coldReadCache[id] = turns
            onLoaded(turns, current.hydrateInPlace)
        case .failure:
            failedThreadIDs.insert(id)
        }
    }
}
