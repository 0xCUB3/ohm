import Foundation
import Observation
import OhmCore

/// What an executor reports for one successful routine run.
public struct OhmRoutineRunResult: Sendable, Hashable {
    public var summary: String
    /// For change-gated routines, `false` records `.skippedNoChange` instead of `.succeeded`.
    public var changed: Bool
    public var contentHash: String?

    public init(summary: String, changed: Bool = true, contentHash: String? = nil) {
        self.summary = summary
        self.changed = changed
        self.contentHash = contentHash
    }
}

/// A loud, user-facing problem with a routine. The scheduler never fails or pauses silently.
public struct OhmRoutineAlert: Sendable, Hashable, Identifiable {
    public enum Kind: Sendable, Hashable {
        /// Every attempt failed; the routine stays enabled (recurring) or is finished (one-shot).
        case failedAfterRetries(attempts: Int)
        /// The failure tripped the 3-consecutive-failure circuit breaker; the routine is paused.
        case pausedAfterFailures
        /// Required tools are unavailable in unattended mode; the routine is paused until resumed.
        case toolsUnavailable([String])
        /// The routine targets a Private Space; it is paused and never runs there.
        case privateSpaceBlocked
        /// `routines.json` could not be read or written.
        case persistenceFailed
    }

    public let id: UUID
    public let routineID: UUID?
    public let routineTitle: String
    public let kind: Kind
    public let message: String
    public let date: Date

    public init(id: UUID = UUID(), routineID: UUID?, routineTitle: String, kind: Kind, message: String, date: Date) {
        self.id = id
        self.routineID = routineID
        self.routineTitle = routineTitle
        self.kind = kind
        self.message = message
        self.date = date
    }
}

public enum OhmRoutineSchedulerError: Error, Equatable, LocalizedError {
    case emptyPrompt
    case invalidCron(String)
    case privateSpace
    case toolsUnavailable([String])
    case notFound(UUID)

    public var errorDescription: String? {
        switch self {
        case .emptyPrompt: return "A routine needs a prompt."
        case .invalidCron(let e): return "“\(e)” is not a valid 5-field cron schedule that ever fires."
        case .privateSpace: return "Routines can't run in a Private Space."
        case .toolsUnavailable(let tools): return "Not available in scheduled runs: \(tools.joined(separator: ", "))."
        case .notFound: return "That routine no longer exists."
        }
    }
}

/// Live scheduler for Living Routines: recurring (cron, daily, weekdays, hourly, page-change) and exact-time
/// one-shots with fast retries.
///
/// Routines persist in their own JSON file, independent of Ask threads, so archiving or deleting the
/// originating thread never pauses them. The executor decides where results land; it receives the routine
/// (including its `threadID`) and may re-home delivery with `update(_:)`.
/// State 0: with no enabled, scheduled routine, the loop sleeps until a mutation wakes it (zero timers).
@MainActor
@Observable
public final class OhmRoutineScheduler {
    public typealias Executor = @Sendable (OhmRoutine) async throws -> OhmRoutineRunResult

    public static var defaultStoreURL: URL {
        URL.applicationSupportDirectory.appending(path: "Ohm/routines.json")
    }

    /// Routines in persisted order (newest first).
    public private(set) var routines: [OhmRoutine] = []
    /// IDs currently executing (single-flight per routine).
    public private(set) var inFlight: Set<UUID> = []
    public private(set) var isStarted = false

    /// Wire to a banner/notification. Called on the main actor for every failure, pause, gate hit, or I/O error.
    @ObservationIgnored public var onAlert: (OhmRoutineAlert) -> Void

    @ObservationIgnored private let storeURL: URL
    @ObservationIgnored private let clock: @Sendable () -> Date
    @ObservationIgnored private let sleep: @Sendable (Duration) async throws -> Void
    @ObservationIgnored private let calendar: Calendar
    @ObservationIgnored private let unattendedTools: @Sendable () -> Set<String>
    @ObservationIgnored private let isPrivateSpace: @Sendable (UUID) -> Bool
    @ObservationIgnored private let executor: Executor
    @ObservationIgnored private var loopTask: Task<Void, Never>?
    @ObservationIgnored private var sleepTask: Task<Void, Error>?

    /// Longest the loop sleeps while something is scheduled, so wall-clock changes and system sleep are caught.
    private static let maxNap: TimeInterval = 60

    public init(
        storeURL: URL = OhmRoutineScheduler.defaultStoreURL,
        clock: @escaping @Sendable () -> Date = { Date() },
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        calendar: Calendar = .current,
        unattendedTools: @escaping @Sendable () -> Set<String> = { [] },
        isPrivateSpace: @escaping @Sendable (UUID) -> Bool = { _ in false },
        executor: @escaping Executor,
        onAlert: @escaping (OhmRoutineAlert) -> Void = { _ in }
    ) {
        self.storeURL = storeURL
        self.clock = clock
        self.sleep = sleep
        self.calendar = calendar
        self.unattendedTools = unattendedTools
        self.isPrivateSpace = isPrivateSpace
        self.executor = executor
        self.onAlert = onAlert
    }

    // MARK: - CRUD

    /// Loads `routines.json`. A missing file is an empty list; an unreadable one is moved aside, alerted, and rethrown.
    public func load() throws {
        guard FileManager.default.fileExists(atPath: storeURL.path) else {
            routines = []
            return
        }
        do {
            routines = try JSONDecoder().decode([OhmRoutine].self, from: Data(contentsOf: storeURL))
        } catch {
            let aside = storeURL.appendingPathExtension("corrupt")
            try? FileManager.default.removeItem(at: aside)
            try? FileManager.default.moveItem(at: storeURL, to: aside)
            alert(nil, "Routines", .persistenceFailed, "Couldn't read saved routines (kept a copy at \(aside.lastPathComponent)): \(error.localizedDescription)")
            throw error
        }
        let now = clock()
        for i in routines.indices where routines[i].isEnabled && routines[i].nextFireAt == nil {
            routines[i].nextFireAt = routines[i].schedule.nextFireDate(after: now, lastRunAt: routines[i].lastRunAt, calendar: calendar)
        }
        wake()
    }

    /// Validates (prompt, cron, Private Space, unattended tools), schedules, and persists a routine.
    @discardableResult
    public func add(_ routine: OhmRoutine) throws -> OhmRoutine {
        var routine = routine
        try validate(routine)
        if routine.title.isEmpty { routine.title = RoutinePromptParser.deriveTitle(from: routine.prompt) }
        routine.nextFireAt = routine.isEnabled
            ? routine.schedule.nextFireDate(after: clock(), lastRunAt: routine.lastRunAt, calendar: calendar)
            : nil
        routines.removeAll { $0.id == routine.id }
        routines.insert(routine, at: 0)
        persistAndWake()
        return routine
    }

    /// Replaces an existing routine (edit title/prompt/schedule/tools, or re-home `threadID`), revalidating it.
    @discardableResult
    public func update(_ routine: OhmRoutine) throws -> OhmRoutine {
        guard let idx = index(routine.id) else { throw OhmRoutineSchedulerError.notFound(routine.id) }
        try validate(routine)
        var routine = routine
        if routine.schedule != routines[idx].schedule || routine.isEnabled != routines[idx].isEnabled {
            routine.nextFireAt = routine.isEnabled
                ? routine.schedule.nextFireDate(after: clock(), lastRunAt: routine.lastRunAt, calendar: calendar)
                : nil
        }
        routines[idx] = routine
        persistAndWake()
        return routine
    }

    /// Enabled routines first, soonest fire first.
    public func list() -> [OhmRoutine] {
        routines.sorted { a, b in
            switch (a.nextFireAt, b.nextFireAt) {
            case let (x?, y?): return x < y
            case (_?, nil): return true
            case (nil, _?): return false
            case (nil, nil): return a.createdAt > b.createdAt
            }
        }
    }

    public func routine(id: UUID) -> OhmRoutine? {
        index(id).map { routines[$0] }
    }

    public func pause(id: UUID) {
        guard let idx = index(id) else { return }
        routines[idx].isEnabled = false
        routines[idx].nextFireAt = nil
        persistAndWake()
    }

    /// Re-enables a routine, clears the failure breaker, and schedules from now (no burst of missed runs).
    public func resume(id: UUID) {
        guard let idx = index(id) else { return }
        routines[idx].isEnabled = true
        routines[idx].consecutiveFailures = 0
        if routines[idx].lastStatus == .pausedAfterFailures { routines[idx].lastStatus = .idle }
        routines[idx].nextFireAt = routines[idx].schedule.nextFireDate(
            after: clock(), lastRunAt: routines[idx].lastRunAt, calendar: calendar
        )
        persistAndWake()
    }

    public func delete(id: UUID) {
        routines.removeAll { $0.id == id }
        persistAndWake()
    }

    /// Tools named on the routine that are not available in unattended mode (empty = ready).
    public func missingTools(for routine: OhmRoutine) -> [String] {
        let available = unattendedTools()
        return routine.requiredTools.filter { !available.contains($0) }
    }

    // MARK: - Running

    /// Runs one routine immediately (with retries), regardless of its schedule.
    /// Returns the final status, or nil if it is missing, paused, already running, or blocked by a gate.
    @discardableResult
    public func runNow(id: UUID) async -> RoutineRunStatus? {
        await launch(id)?.value
    }

    /// Runs every enabled routine whose `nextFireAt` has passed, concurrently, and waits for all of them.
    public func runDue() async {
        for task in launchDue() { _ = await task.value }
    }

    /// Starts the background loop. Due runs execute concurrently and never block other routines' timing.
    public func start() {
        guard loopTask == nil else { return }
        isStarted = true
        loopTask = Task { [weak self] in
            while !Task.isCancelled {
                // Hold self only between naps so an un-stopped scheduler can still deinit.
                guard let sleeper = self?.armNap() else { return }
                _ = await sleeper.result
            }
        }
    }

    /// Stops scheduling. Runs already in flight finish and are recorded.
    public func stop() {
        loopTask?.cancel()
        loopTask = nil
        sleepTask?.cancel()
        isStarted = false
    }

    // MARK: - Internals

    private func index(_ id: UUID) -> Int? {
        routines.firstIndex { $0.id == id }
    }

    private func validate(_ routine: OhmRoutine) throws {
        guard !routine.prompt.isEmpty else { throw OhmRoutineSchedulerError.emptyPrompt }
        if case .cron(let expression) = routine.schedule,
           CronExpression(expression)?.nextDate(after: clock(), calendar: calendar) == nil {
            throw OhmRoutineSchedulerError.invalidCron(expression)
        }
        guard !isPrivateSpace(routine.spaceID) else { throw OhmRoutineSchedulerError.privateSpace }
        let missing = missingTools(for: routine)
        guard missing.isEmpty else { throw OhmRoutineSchedulerError.toolsUnavailable(missing) }
    }

    @discardableResult
    private func launchDue() -> [Task<RoutineRunStatus?, Never>] {
        let now = clock()
        return routines
            .filter { r in r.isEnabled && (r.nextFireAt.map { $0 <= now } ?? false) }
            .compactMap { launch($0.id) }
    }

    /// Applies pre-run gates synchronously and claims the single-flight slot before any await.
    private func launch(_ id: UUID) -> Task<RoutineRunStatus?, Never>? {
        guard let idx = index(id), routines[idx].isEnabled, !inFlight.contains(id) else { return nil }
        let routine = routines[idx]
        if isPrivateSpace(routine.spaceID) {
            block(idx, .privateSpaceBlocked, "“\(routine.title)” is in a Private Space, so it was paused and did not run.")
            return nil
        }
        let missing = missingTools(for: routine)
        if !missing.isEmpty {
            block(idx, .toolsUnavailable(missing),
                  "“\(routine.title)” was paused: \(missing.joined(separator: ", ")) can't run unattended.")
            return nil
        }
        inFlight.insert(id)
        routines[idx].lastStatus = .running
        return Task { await self.perform(routine) }
    }

    private func block(_ idx: Int, _ kind: OhmRoutineAlert.Kind, _ message: String) {
        routines[idx].isEnabled = false
        routines[idx].nextFireAt = nil
        routines[idx].lastStatus = .failed
        routines[idx].lastSummary = message
        persist()
        alert(routines[idx].id, routines[idx].title, kind, message)
    }

    private func perform(_ routine: OhmRoutine) async -> RoutineRunStatus? {
        defer { inFlight.remove(routine.id) }
        let started = clock()
        var attempts = 0
        var result: OhmRoutineRunResult?
        var lastError: Error?
        while true {
            attempts += 1
            do {
                result = try await executor(routine)
                break
            } catch {
                lastError = error
                guard attempts <= routine.maxRetries, !Task.isCancelled else { break }
                let backoff = min(routine.retryBackoffSeconds * pow(2, Double(attempts - 1)), Self.maxNap)
                try? await sleep(.milliseconds(Int(backoff * 1000)))
            }
        }

        // Deleted mid-run: nothing to record.
        guard let idx = index(routine.id) else { return nil }
        let now = clock()
        let durationMs = Int(max(0, now.timeIntervalSince(started)) * 1000)
        var updated = routines[idx]
        let status: RoutineRunStatus
        if let result {
            let ran: RoutineRunStatus = (updated.schedule.requiresChangeGate && !result.changed) ? .skippedNoChange : .succeeded
            status = updated.recordOutcome(status: ran, summary: result.summary, changed: result.changed,
                                           durationMs: durationMs, contentHash: result.contentHash, now: now)
        } else {
            let reason = lastError?.localizedDescription ?? "Unknown error"
            let summary = attempts > 1 ? "Failed after \(attempts) attempts: \(reason)" : "Failed: \(reason)"
            status = updated.recordOutcome(status: .failed, summary: summary, changed: false,
                                           durationMs: durationMs, now: now)
        }
        if updated.schedule.isOneShot {
            updated.isEnabled = false
            updated.nextFireAt = nil
        } else {
            updated.nextFireAt = updated.isEnabled
                ? updated.schedule.nextFireDate(after: now, lastRunAt: updated.lastRunAt, calendar: calendar)
                : nil
        }
        routines[idx] = updated
        persistAndWake()

        if status == .pausedAfterFailures {
            alert(updated.id, updated.title, .pausedAfterFailures,
                  "“\(updated.title)” failed 3 times in a row and was paused. \(updated.lastSummary ?? "")")
        } else if status == .failed {
            alert(updated.id, updated.title, .failedAfterRetries(attempts: attempts),
                  "“\(updated.title)” didn't run. \(updated.lastSummary ?? "")")
        }
        return status
    }

    /// Launches due runs, then returns a cancellable nap until the next fire (or indefinitely in State 0).
    private func armNap() -> Task<Void, Error> {
        launchDue()
        let nap: Duration
        if let next = routines.compactMap({ $0.isEnabled ? $0.nextFireAt : nil }).min() {
            let wait = min(max(next.timeIntervalSince(clock()), 0.01), Self.maxNap)
            nap = .milliseconds(Int(wait * 1000))
        } else {
            nap = .seconds(86_400 * 365) // State 0: zero timers until a mutation wakes the loop.
        }
        let sleeper = Task { [sleep] in try await sleep(nap) }
        sleepTask = sleeper
        return sleeper
    }

    private func wake() {
        sleepTask?.cancel()
    }

    private func persistAndWake() {
        persist()
        wake()
    }

    private func persist() {
        do {
            try FileManager.default.createDirectory(at: storeURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(routines).write(to: storeURL, options: .atomic)
        } catch {
            alert(nil, "Routines", .persistenceFailed, "Couldn't save routines: \(error.localizedDescription)")
        }
    }

    private func alert(_ id: UUID?, _ title: String, _ kind: OhmRoutineAlert.Kind, _ message: String) {
        onAlert(OhmRoutineAlert(routineID: id, routineTitle: title, kind: kind, message: message, date: clock()))
    }
}
