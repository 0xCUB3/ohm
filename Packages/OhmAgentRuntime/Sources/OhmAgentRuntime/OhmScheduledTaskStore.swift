import Dispatch
import Foundation
import OhmCore
import Synchronization

// MARK: - Types

/// Errors thrown when validating, locating, or authorizing scheduled tasks.
public enum OhmScheduledTaskError: Error, Sendable, Equatable {
    case notFound(UUID)
    case unauthorized(UUID)
    case emptyTitle
    case emptyPrompt
    case invalidSchedule(String)
}

/// Terminal outcome recorded after a scheduled task fires.
public enum OhmScheduledTaskStatus: String, Sendable, Codable, Equatable {
    case succeeded
    case skippedByGate
    case failed
}

/// How a firing scheduled task delivers its prompt to a bound thread.
public enum OhmScheduledTaskSendMode: String, Sendable, Codable, Equatable {
    case queue
    case auto
}

/// When a scheduled task fires next.
public enum OhmTaskSchedule: Sendable, Codable, Equatable {
    case interval(everySeconds: Int)
    case fixedTime(hour: Int, minute: Int, weekdays: [Int]?)
    case once(runAt: Date)

    // MARK: - Actions - Calculation

    /// Validates schedule bounds before persistence or arming.
    public func validate() throws {
        switch self {
        case .interval(let everySeconds):
            guard everySeconds > 0 else {
                throw OhmScheduledTaskError.invalidSchedule("Interval must be greater than zero seconds.")
            }
        case .fixedTime(let hour, let minute, let weekdays):
            guard (0...23).contains(hour) else {
                throw OhmScheduledTaskError.invalidSchedule("Hour must be between 0 and 23.")
            }
            guard (0...59).contains(minute) else {
                throw OhmScheduledTaskError.invalidSchedule("Minute must be between 0 and 59.")
            }
            if let weekdays {
                for weekday in weekdays where !(1...7).contains(weekday) {
                    throw OhmScheduledTaskError.invalidSchedule("Weekday must be between 1 and 7.")
                }
            }
        case .once:
            break
        }
    }

    /// Returns the next fire date strictly after `reference`, using `calendar` for timezone and DST rules.
    public func nextFireDate(after reference: Date, calendar: Calendar = .current) -> Date? {
        switch self {
        case .interval(let everySeconds):
            guard everySeconds > 0 else { return nil }
            return reference.addingTimeInterval(TimeInterval(everySeconds))
        case .fixedTime(let hour, let minute, let weekdays):
            guard (0...23).contains(hour), (0...59).contains(minute) else { return nil }
            let normalizedDays = Set((weekdays ?? []).filter { (1...7).contains($0) }).sorted()
            if normalizedDays.isEmpty {
                let components = DateComponents(hour: hour, minute: minute, second: 0)
                return calendar.nextDate(
                    after: reference, matching: components, matchingPolicy: .nextTimePreservingSmallerComponents,
                    repeatedTimePolicy: .first, direction: .forward)
            }
            return normalizedDays.compactMap { weekday in
                let components = DateComponents(hour: hour, minute: minute, second: 0, weekday: weekday)
                return calendar.nextDate(
                    after: reference, matching: components, matchingPolicy: .nextTimePreservingSmallerComponents,
                    repeatedTimePolicy: .first, direction: .forward)
            }.min()
        case .once(let runAt):
            return runAt > reference ? runAt : nil
        }
    }

    /// Whether this schedule disables itself after firing once.
    public var isOnce: Bool {
        if case .once = self { return true }
        return false
    }
}

/// Persisted definition and runtime bookkeeping for one scheduled task.
public struct OhmScheduledTask: Sendable, Codable, Identifiable, Equatable {
    public let id: UUID
    public var title: String
    public var prompt: String
    public var schedule: OhmTaskSchedule
    public var enabled: Bool
    public var boundThreadID: UUID?
    public var ownerThreadID: UUID?
    public var ownerSpaceID: UUID?
    public var freshSession: Bool
    public var sendMode: OhmScheduledTaskSendMode
    public var workspacePath: String?
    /// Legacy optional field kept for JSON compatibility; arbitrary shell execution is permanently disabled.
    public var gateScript: String?
    public var lastRunAt: Date?
    public var nextRunAt: Date?
    public var lastStatus: OhmScheduledTaskStatus?
    public var lastStatusNote: String?

    public init(
        id: UUID = UUID(),
        title: String,
        prompt: String,
        schedule: OhmTaskSchedule,
        enabled: Bool = true,
        boundThreadID: UUID? = nil,
        ownerThreadID: UUID? = nil,
        ownerSpaceID: UUID? = nil,
        freshSession: Bool = true,
        sendMode: OhmScheduledTaskSendMode = .queue,
        workspacePath: String? = nil,
        gateScript: String? = nil,
        lastRunAt: Date? = nil,
        nextRunAt: Date? = nil,
        lastStatus: OhmScheduledTaskStatus? = nil,
        lastStatusNote: String? = nil
    ) {
        self.id = id
        self.title = title
        self.prompt = prompt
        self.schedule = schedule
        self.enabled = enabled
        self.boundThreadID = boundThreadID
        self.ownerThreadID = ownerThreadID
        self.ownerSpaceID = ownerSpaceID
        self.freshSession = freshSession
        self.sendMode = sendMode
        self.workspacePath = workspacePath
        self.gateScript = gateScript
        self.lastRunAt = lastRunAt
        self.nextRunAt = nextRunAt
        self.lastStatus = lastStatus
        self.lastStatusNote = lastStatusNote
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        title = try c.decode(String.self, forKey: .title)
        prompt = try c.decode(String.self, forKey: .prompt)
        schedule = try c.decode(OhmTaskSchedule.self, forKey: .schedule)
        enabled = try c.decode(Bool.self, forKey: .enabled)
        boundThreadID = try c.decodeIfPresent(UUID.self, forKey: .boundThreadID)
        ownerThreadID = try c.decodeIfPresent(UUID.self, forKey: .ownerThreadID)
        ownerSpaceID = try c.decodeIfPresent(UUID.self, forKey: .ownerSpaceID)
        freshSession = try c.decode(Bool.self, forKey: .freshSession)
        sendMode = try c.decodeIfPresent(OhmScheduledTaskSendMode.self, forKey: .sendMode) ?? .queue
        workspacePath = try c.decodeIfPresent(String.self, forKey: .workspacePath)
        gateScript = try c.decodeIfPresent(String.self, forKey: .gateScript)
        lastRunAt = try c.decodeIfPresent(Date.self, forKey: .lastRunAt)
        nextRunAt = try c.decodeIfPresent(Date.self, forKey: .nextRunAt)
        lastStatus = try c.decodeIfPresent(OhmScheduledTaskStatus.self, forKey: .lastStatus)
        lastStatusNote = try c.decodeIfPresent(String.self, forKey: .lastStatusNote)
    }
}

/// Pure dispatch decision guard verifying scheduled-task invariants.
public struct ScheduledTaskDispatchGate: Sendable, Equatable {
    public private(set) var enabled = false
    public private(set) var isOnce = false
    public private(set) var hasGateScript = false
    public private(set) var gatePassed = false
    public private(set) var fires = false
    public private(set) var dispatchesLLM = false
    public private(set) var enabledAfter = false

    public init() {}

    // gdp: law Disabled tasks never fire: !enabled implies !fires
    // gdp: law Disabled tasks never dispatch LLM: !enabled implies !dispatchesLLM
    // gdp: law Once schedules disable after firing: (isOnce && fires) implies !enabledAfter
    // gdp: law Non-zero gate skips LLM dispatch: (hasGateScript && !gatePassed) implies !dispatchesLLM
    // gdp: law LLM dispatch requires firing: dispatchesLLM implies fires
    // gdp: law Firing a repeating task keeps it enabled: (fires && !isOnce) implies enabledAfter

    /// Evaluates whether a due task may fire, whether it dispatches to an LLM, and whether it remains enabled.
    public mutating func evaluate(enabled: Bool, isOnce: Bool, hasGateScript: Bool, gatePassed: Bool) {
        self.enabled = enabled
        self.isOnce = isOnce
        self.hasGateScript = hasGateScript
        self.gatePassed = gatePassed
        if !enabled {
            fires = false
            dispatchesLLM = false
            enabledAfter = false
        } else {
            fires = true
            dispatchesLLM = !hasGateScript || gatePassed
            enabledAfter = !isOnce
        }
    }
}

// MARK: - Store

/// Zero-idle scheduled task store backed by a single coalesced `DispatchSourceTimer`.
///
/// No directory or file is created on disk when zero tasks exist, and no timer is armed
/// when zero enabled tasks have a pending `nextRunAt`. Shell `gateScript` execution is removed.
public final class OhmScheduledTaskStore: Sendable {
    // MARK: - Types

    public typealias GateRunner = @Sendable (_ script: String, _ workspacePath: String?) async -> Bool
    public typealias DispatchHandler = @Sendable (_ task: OhmScheduledTask) async throws -> Void
    public typealias DeliveryHandler = @Sendable (_ task: OhmScheduledTask) async throws -> Bool

    private struct State {
        var loaded = false
        var tasks: [UUID: OhmScheduledTask] = [:]
        var timer: DispatchSourceTimer?
        var armedFireDate: Date?
        var inFlightIDs: Set<UUID> = []
    }

    // MARK: - Static Variables

    public static let legacyGateDisabledNote = "legacy shell gate scripts are disabled"
    public static let defaultStoreURL: URL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/Ohm/Ask/schedules.json")

    // MARK: - Variables

    public let storeURL: URL
    private let calendar: Calendar
    private let now: @Sendable () -> Date
    private let gateRunner: GateRunner?
    private let deliveryHandler: DeliveryHandler
    private let timerQueue: DispatchQueue
    private let state = Mutex<State>(State())

    /// Whether the single coalesced timer is currently armed (false means 0 wakeups/min).
    public var hasArmedTimer: Bool { state.withLock { $0.timer != nil } }

    /// The exact fire date currently armed on the coalesced timer, if any.
    public var armedFireDate: Date? { state.withLock { $0.armedFireDate } }

    // MARK: - Initializers

    public init(
        storeURL: URL = OhmScheduledTaskStore.defaultStoreURL,
        calendar: Calendar = .current,
        now: @escaping @Sendable () -> Date = Date.init,
        gateRunner: GateRunner? = nil,
        dispatchHandler: @escaping DispatchHandler = { _ in }
    ) {
        self.storeURL = storeURL
        self.calendar = calendar
        self.now = now
        self.gateRunner = gateRunner
        self.deliveryHandler = { task in
            try await dispatchHandler(task)
            return true
        }
        self.timerQueue = DispatchQueue(label: "app.ohm.agent.scheduler", qos: .utility)
    }

    public init(
        storeURL: URL = OhmScheduledTaskStore.defaultStoreURL,
        calendar: Calendar = .current,
        now: @escaping @Sendable () -> Date = Date.init,
        gateRunner: GateRunner? = nil,
        delivering: @escaping DeliveryHandler
    ) {
        self.storeURL = storeURL
        self.calendar = calendar
        self.now = now
        self.gateRunner = gateRunner
        self.deliveryHandler = delivering
        self.timerQueue = DispatchQueue(label: "app.ohm.agent.scheduler", qos: .utility)
    }

    deinit { stopTimer() }

    // MARK: - Actions - CRUD

    /// Loads persisted tasks if present on disk and arms the timer for the earliest due task.
    public func loadIfNeeded() {
        let shouldArm: Date? = state.withLock { current in
            guard !current.loaded else { return nil }
            loadLocked(&current)
            return earliestFireDate(in: current.tasks)
        }
        if let shouldArm { armTimer(for: shouldArm) }
    }

    /// Returns true if the caller matching `(ownerThreadID, ownerSpaceID)` may access `task`.
    public static func isAuthorized(
        _ task: OhmScheduledTask, ownerThreadID: UUID? = nil, ownerSpaceID: UUID? = nil
    ) -> Bool {
        task.ownerSpaceID == ownerSpaceID && task.ownerThreadID == ownerThreadID
    }

    /// Returns tasks visible to the given owner filter, sorted by next fire date, then title, then id.
    public func list(ownerThreadID: UUID? = nil, ownerSpaceID: UUID? = nil) -> [OhmScheduledTask] {
        state.withLock { current in
            if !current.loaded { loadLocked(&current) }
            return current.tasks.values
                .filter { Self.isAuthorized($0, ownerThreadID: ownerThreadID, ownerSpaceID: ownerSpaceID) }
                .sorted { lhs, rhs in
                    switch (lhs.nextRunAt, rhs.nextRunAt) {
                    case (let left?, let right?) where left != right: return left < right
                    case (_?, nil): return true
                    case (nil, _?): return false
                    default:
                        let titleOrder = lhs.title.localizedStandardCompare(rhs.title)
                        return titleOrder != .orderedSame
                            ? titleOrder == .orderedAscending : lhs.id.uuidString < rhs.id.uuidString
                    }
                }
        }
    }

    /// Returns the task matching `id` if present and authorized for `(ownerThreadID, ownerSpaceID)`.
    public func task(id: UUID, ownerThreadID: UUID? = nil, ownerSpaceID: UUID? = nil) -> OhmScheduledTask? {
        state.withLock { current in
            if !current.loaded { loadLocked(&current) }
            guard let found = current.tasks[id],
                Self.isAuthorized(found, ownerThreadID: ownerThreadID, ownerSpaceID: ownerSpaceID)
            else { return nil }
            return found
        }
    }

    /// Creates, validates, persists, and schedules a new task.
    @discardableResult
    public func create(
        id: UUID = UUID(),
        title: String,
        prompt: String,
        schedule: OhmTaskSchedule,
        enabled: Bool = true,
        boundThreadID: UUID? = nil,
        ownerThreadID: UUID? = nil,
        ownerSpaceID: UUID? = nil,
        freshSession: Bool = true,
        sendMode: OhmScheduledTaskSendMode = .queue,
        workspacePath: String? = nil,
        gateScript: String? = nil
    ) throws -> OhmScheduledTask {
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedPrompt = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty else { throw OhmScheduledTaskError.emptyTitle }
        guard !trimmedPrompt.isEmpty else { throw OhmScheduledTaskError.emptyPrompt }
        try schedule.validate()

        let reference = now()
        let computedNext = enabled ? schedule.nextFireDate(after: reference, calendar: calendar) : nil
        let effectiveEnabled = enabled && (computedNext != nil || !schedule.isOnce)

        let task = OhmScheduledTask(
            id: id, title: trimmedTitle, prompt: trimmedPrompt, schedule: schedule, enabled: effectiveEnabled,
            boundThreadID: boundThreadID, ownerThreadID: ownerThreadID ?? boundThreadID, ownerSpaceID: ownerSpaceID,
            freshSession: freshSession, sendMode: sendMode, workspacePath: Self.cleanOptional(workspacePath),
            gateScript: Self.cleanOptional(gateScript), lastRunAt: nil,
            nextRunAt: effectiveEnabled ? computedNext : nil, lastStatus: nil)

        let nextFire = try state.withLock { current -> Date? in
            if !current.loaded { loadLocked(&current) }
            current.tasks[task.id] = task
            try persist(Array(current.tasks.values))
            return earliestFireDate(in: current.tasks)
        }
        reconcileTimer(with: nextFire)
        return task
    }

    /// Mutates, re-validates, persists, and reschedules an existing task after checking ownership.
    @discardableResult
    public func update(
        id: UUID, ownerThreadID: UUID? = nil, ownerSpaceID: UUID? = nil,
        _ mutate: (inout OhmScheduledTask) -> Void
    ) throws -> OhmScheduledTask {
        let reference = now()
        let (updated, nextFire) = try state.withLock { current -> (OhmScheduledTask, Date?) in
            if !current.loaded { loadLocked(&current) }
            guard let existing = current.tasks[id] else { throw OhmScheduledTaskError.notFound(id) }
            guard Self.isAuthorized(existing, ownerThreadID: ownerThreadID, ownerSpaceID: ownerSpaceID) else {
                throw OhmScheduledTaskError.unauthorized(id)
            }
            var candidate = existing
            mutate(&candidate)
            candidate = OhmScheduledTask(
                id: existing.id,
                title: candidate.title.trimmingCharacters(in: .whitespacesAndNewlines),
                prompt: candidate.prompt.trimmingCharacters(in: .whitespacesAndNewlines),
                schedule: candidate.schedule, enabled: candidate.enabled,
                boundThreadID: candidate.boundThreadID, ownerThreadID: existing.ownerThreadID,
                ownerSpaceID: existing.ownerSpaceID, freshSession: candidate.freshSession,
                sendMode: candidate.sendMode, workspacePath: Self.cleanOptional(candidate.workspacePath),
                gateScript: Self.cleanOptional(candidate.gateScript), lastRunAt: candidate.lastRunAt,
                nextRunAt: candidate.nextRunAt, lastStatus: candidate.lastStatus,
                lastStatusNote: candidate.lastStatusNote)
            guard !candidate.title.isEmpty else { throw OhmScheduledTaskError.emptyTitle }
            guard !candidate.prompt.isEmpty else { throw OhmScheduledTaskError.emptyPrompt }
            try candidate.schedule.validate()

            if !candidate.enabled {
                candidate.nextRunAt = nil
            } else if existing.schedule != candidate.schedule || !existing.enabled || candidate.nextRunAt == nil {
                candidate.nextRunAt = candidate.schedule.nextFireDate(after: reference, calendar: calendar)
                if candidate.schedule.isOnce && candidate.nextRunAt == nil { candidate.enabled = false }
            }
            current.tasks[id] = candidate
            try persist(Array(current.tasks.values))
            return (candidate, earliestFireDate(in: current.tasks))
        }
        reconcileTimer(with: nextFire)
        return updated
    }

    /// Disables a task so it will not fire until resumed.
    @discardableResult
    public func pause(id: UUID, ownerThreadID: UUID? = nil, ownerSpaceID: UUID? = nil) throws -> OhmScheduledTask {
        try update(id: id, ownerThreadID: ownerThreadID, ownerSpaceID: ownerSpaceID) {
            $0.enabled = false
            $0.nextRunAt = nil
        }
    }

    /// Re-enables a task and computes its next fire date from now.
    @discardableResult
    public func resume(id: UUID, ownerThreadID: UUID? = nil, ownerSpaceID: UUID? = nil) throws -> OhmScheduledTask {
        let reference = now()
        return try update(id: id, ownerThreadID: ownerThreadID, ownerSpaceID: ownerSpaceID) { task in
            task.enabled = true
            task.nextRunAt = task.schedule.nextFireDate(after: reference, calendar: calendar)
            if task.schedule.isOnce && task.nextRunAt == nil { task.enabled = false }
        }
    }

    /// Deletes a task after checking ownership. Removes `schedules.json` if it was the last task.
    public func delete(id: UUID, ownerThreadID: UUID? = nil, ownerSpaceID: UUID? = nil) throws {
        let nextFire = try state.withLock { current -> Date? in
            if !current.loaded { loadLocked(&current) }
            guard let existing = current.tasks[id] else { throw OhmScheduledTaskError.notFound(id) }
            guard Self.isAuthorized(existing, ownerThreadID: ownerThreadID, ownerSpaceID: ownerSpaceID) else {
                throw OhmScheduledTaskError.unauthorized(id)
            }
            current.tasks.removeValue(forKey: id)
            try persist(Array(current.tasks.values))
            return earliestFireDate(in: current.tasks)
        }
        reconcileTimer(with: nextFire)
    }

    // MARK: - Actions - Execution

    /// Executes a task immediately using the same `inFlightIDs` claim as timer fires.
    @discardableResult
    public func runNow(
        id: UUID, ownerThreadID: UUID? = nil, ownerSpaceID: UUID? = nil
    ) async throws -> OhmScheduledTaskStatus {
        let claimed: OhmScheduledTask? = try state.withLock { current in
            if !current.loaded { loadLocked(&current) }
            guard let found = current.tasks[id] else { throw OhmScheduledTaskError.notFound(id) }
            guard Self.isAuthorized(found, ownerThreadID: ownerThreadID, ownerSpaceID: ownerSpaceID) else {
                throw OhmScheduledTaskError.unauthorized(id)
            }
            guard current.inFlightIDs.insert(id).inserted else { return nil }
            return found
        }
        guard let claimed else { return .skippedByGate }
        return await executeClaimed(task: claimed, manual: true)
    }

    /// Cancels any armed timer without deleting tasks (e.g. during shutdown).
    public func stopTimer() {
        let existingTimer = state.withLock { current -> DispatchSourceTimer? in
            defer {
                current.timer = nil
                current.armedFireDate = nil
            }
            return current.timer
        }
        existingTimer?.cancel()
    }

    // MARK: - Actions - Timer & Persistence

    private func reconcileTimer(with earliest: Date?) {
        stopTimer()
        if let earliest { armTimer(for: earliest) }
    }

    private func armTimer(for fireDate: Date) {
        let delay = max(0, fireDate.timeIntervalSince(now()))
        let timer = DispatchSource.makeTimerSource(queue: timerQueue)
        timer.schedule(deadline: .now() + delay, repeating: .never, leeway: .milliseconds(50))
        timer.setEventHandler { [weak self] in self?.handleTimerFired() }
        let replaced = state.withLock { current -> DispatchSourceTimer? in
            defer {
                current.timer = timer
                current.armedFireDate = fireDate
            }
            return current.timer
        }
        replaced?.cancel()
        timer.resume()
    }

    private func handleTimerFired() {
        let reference = now()
        let (dueTasks, nextFutureDate) = state.withLock { current -> ([OhmScheduledTask], Date?) in
            guard current.loaded else { return ([], nil) }
            current.timer = nil
            current.armedFireDate = nil
            var due: [OhmScheduledTask] = []
            for task in current.tasks.values
            where task.enabled && (task.nextRunAt.map { $0 <= reference } ?? false)
                && current.inFlightIDs.insert(task.id).inserted
            {
                due.append(task)
            }
            let remaining = current.tasks.values
                .filter { $0.enabled && !current.inFlightIDs.contains($0.id) }
                .compactMap(\.nextRunAt)
                .min()
            return (due, remaining)
        }
        reconcileTimer(with: nextFutureDate)
        for task in dueTasks {
            Task { [weak self] in
                guard let self else { return }
                await self.executeClaimed(task: task, manual: false)
            }
        }
    }

    @discardableResult
    private func executeClaimed(task: OhmScheduledTask, manual: Bool) async -> OhmScheduledTaskStatus {
        let hasLegacyGateScript =
            task.gateScript.map { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } ?? false
        if hasLegacyGateScript, gateRunner == nil {
            let reference = now()
            let nextFire = state.withLock { current -> Date? in
                current.inFlightIDs.remove(task.id)
                guard var stored = current.tasks[task.id] else { return earliestFireDate(in: current.tasks) }
                stored.enabled = false
                stored.nextRunAt = nil
                stored.lastRunAt = reference
                stored.lastStatus = .failed
                stored.lastStatusNote = Self.legacyGateDisabledNote
                current.tasks[task.id] = stored
                try? persist(Array(current.tasks.values))
                return earliestFireDate(in: current.tasks)
            }
            reconcileTimer(with: nextFire)
            return .failed
        }

        let useInjectedGate = gateRunner != nil && hasLegacyGateScript
        let gatePassed: Bool
        if let runner = gateRunner, let script = task.gateScript {
            gatePassed = await runner(script, task.workspacePath)
        } else {
            gatePassed = true
        }

        // Re-check task existence and enabled state immediately before dispatch.
        let liveTask: OhmScheduledTask? = state.withLock { current in
            guard let stored = current.tasks[task.id] else {
                current.inFlightIDs.remove(task.id)
                return nil
            }
            if !manual && !stored.enabled {
                current.inFlightIDs.remove(task.id)
                return nil
            }
            return stored
        }
        guard let liveTask else {
            reconcileTimer(with: state.withLock { earliestFireDate(in: $0.tasks) })
            return .skippedByGate
        }

        var gate = ScheduledTaskDispatchGate()
        gate.evaluate(
            enabled: manual ? true : liveTask.enabled,
            isOnce: liveTask.schedule.isOnce,
            hasGateScript: useInjectedGate,
            gatePassed: gatePassed)

        let finishedStatus: OhmScheduledTaskStatus
        if !gate.fires || !gate.dispatchesLLM {
            finishedStatus = .skippedByGate
        } else {
            do {
                let delivered = try await deliveryHandler(liveTask)
                finishedStatus = delivered ? .succeeded : .failed
            } catch {
                finishedStatus = .failed
            }
        }

        let reference = now()
        let nextFire = state.withLock { current -> Date? in
            current.inFlightIDs.remove(task.id)
            guard var stored = current.tasks[task.id] else { return earliestFireDate(in: current.tasks) }
            stored.lastRunAt = reference
            stored.lastStatus = finishedStatus
            stored.lastStatusNote = nil
            let consumeOnce = stored.schedule.isOnce && gate.fires && finishedStatus != .failed
            if !manual {
                if consumeOnce {
                    stored.enabled = false
                    stored.nextRunAt = nil
                } else if stored.schedule.isOnce && finishedStatus == .failed {
                    stored.nextRunAt = nil
                } else if stored.enabled {
                    stored.nextRunAt = stored.schedule.nextFireDate(after: reference, calendar: calendar)
                }
            } else if consumeOnce {
                stored.enabled = false
                stored.nextRunAt = nil
            }
            current.tasks[task.id] = stored
            try? persist(Array(current.tasks.values))
            return earliestFireDate(in: current.tasks)
        }
        reconcileTimer(with: nextFire)
        return finishedStatus
    }

    private func earliestFireDate(in tasks: [UUID: OhmScheduledTask]) -> Date? {
        tasks.values.filter(\.enabled).compactMap(\.nextRunAt).min()
    }

    private func loadLocked(_ current: inout State) {
        current.loaded = true
        guard let data = try? Data(contentsOf: storeURL),
            let decoded = try? Self.makeDecoder().decode([OhmScheduledTask].self, from: data)
        else { return }
        let reference = now()
        for var task in decoded {
            if task.enabled && task.nextRunAt == nil {
                task.nextRunAt = task.schedule.nextFireDate(after: reference, calendar: calendar)
                if task.schedule.isOnce && task.nextRunAt == nil { task.enabled = false }
            }
            current.tasks[task.id] = task
        }
    }

    private func persist(_ tasks: [OhmScheduledTask]) throws {
        let fm = FileManager.default
        if tasks.isEmpty {
            if fm.fileExists(atPath: storeURL.path) { try fm.removeItem(at: storeURL) }
            return
        }
        let dir = storeURL.deletingLastPathComponent()
        if !fm.fileExists(atPath: dir.path) {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            _ = chmod(dir.path, 0o700)
        }
        let sorted = tasks.sorted { $0.id.uuidString < $1.id.uuidString }
        try PrivateFile.replace(storeURL, with: try Self.makeEncoder().encode(sorted))
    }

    private static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(iso8601Formatter(fractionalSeconds: true).string(from: date))
        }
        return encoder
    }

    private static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let string = try container.decode(String.self)
            if let date = iso8601Formatter(fractionalSeconds: true).date(from: string)
                ?? iso8601Formatter(fractionalSeconds: false).date(from: string)
            {
                return date
            }
            throw DecodingError.dataCorruptedError(
                in: container, debugDescription: "Invalid ISO-8601 date string: \(string)")
        }
        return decoder
    }

    private static func iso8601Formatter(fractionalSeconds: Bool) -> ISO8601DateFormatter {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions =
            fractionalSeconds ? [.withInternetDateTime, .withFractionalSeconds] : [.withInternetDateTime]
        return formatter
    }

    private static func cleanOptional(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }
}
