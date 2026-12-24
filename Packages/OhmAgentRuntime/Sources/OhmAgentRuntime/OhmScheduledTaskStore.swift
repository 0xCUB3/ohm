import Dispatch
import Foundation
import Synchronization

// MARK: - Types

/// Errors thrown when validating or locating scheduled tasks.
public enum OhmScheduledTaskError: Error, Sendable, Equatable {
    case notFound(UUID)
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
                    after: reference,
                    matching: components,
                    matchingPolicy: .nextTimePreservingSmallerComponents,
                    repeatedTimePolicy: .first,
                    direction: .forward
                )
            }
            return normalizedDays.compactMap { weekday in
                let components = DateComponents(hour: hour, minute: minute, second: 0, weekday: weekday)
                return calendar.nextDate(
                    after: reference,
                    matching: components,
                    matchingPolicy: .nextTimePreservingSmallerComponents,
                    repeatedTimePolicy: .first,
                    direction: .forward
                )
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
    public var freshSession: Bool
    public var sendMode: OhmScheduledTaskSendMode
    public var workspacePath: String?
    public var gateScript: String?
    public var lastRunAt: Date?
    public var nextRunAt: Date?
    public var lastStatus: OhmScheduledTaskStatus?

    public init(
        id: UUID = UUID(),
        title: String,
        prompt: String,
        schedule: OhmTaskSchedule,
        enabled: Bool = true,
        boundThreadID: UUID? = nil,
        freshSession: Bool = true,
        sendMode: OhmScheduledTaskSendMode = .queue,
        workspacePath: String? = nil,
        gateScript: String? = nil,
        lastRunAt: Date? = nil,
        nextRunAt: Date? = nil,
        lastStatus: OhmScheduledTaskStatus? = nil
    ) {
        self.id = id
        self.title = title
        self.prompt = prompt
        self.schedule = schedule
        self.enabled = enabled
        self.boundThreadID = boundThreadID
        self.freshSession = freshSession
        self.sendMode = sendMode
        self.workspacePath = workspacePath
        self.gateScript = gateScript
        self.lastRunAt = lastRunAt
        self.nextRunAt = nextRunAt
        self.lastStatus = lastStatus
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        title = try container.decode(String.self, forKey: .title)
        prompt = try container.decode(String.self, forKey: .prompt)
        schedule = try container.decode(OhmTaskSchedule.self, forKey: .schedule)
        enabled = try container.decode(Bool.self, forKey: .enabled)
        boundThreadID = try container.decodeIfPresent(UUID.self, forKey: .boundThreadID)
        freshSession = try container.decode(Bool.self, forKey: .freshSession)
        sendMode = try container.decodeIfPresent(OhmScheduledTaskSendMode.self, forKey: .sendMode) ?? .queue
        workspacePath = try container.decodeIfPresent(String.self, forKey: .workspacePath)
        gateScript = try container.decodeIfPresent(String.self, forKey: .gateScript)
        lastRunAt = try container.decodeIfPresent(Date.self, forKey: .lastRunAt)
        nextRunAt = try container.decodeIfPresent(Date.self, forKey: .nextRunAt)
        lastStatus = try container.decodeIfPresent(OhmScheduledTaskStatus.self, forKey: .lastStatus)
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
/// when zero enabled tasks have a pending `nextRunAt`.
public final class OhmScheduledTaskStore: Sendable {
    // MARK: - Types

    public typealias GateRunner = @Sendable (_ script: String, _ workspacePath: String?) async -> Bool
    public typealias DispatchHandler = @Sendable (_ task: OhmScheduledTask) async throws -> Void

    private struct State {
        var loaded = false
        var tasks: [UUID: OhmScheduledTask] = [:]
        var timer: DispatchSourceTimer?
        var armedFireDate: Date?
        var inFlightIDs: Set<UUID> = []
    }

    // MARK: - Static Variables

    public static let defaultStoreURL: URL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/Ohm/Ask/schedules.json")

    private static let defaultGateTimeout: TimeInterval = 10

    // MARK: - Variables

    public let storeURL: URL
    private let calendar: Calendar
    private let now: @Sendable () -> Date
    private let gateRunner: GateRunner
    private let dispatchHandler: DispatchHandler
    private let timerQueue: DispatchQueue
    private let state = Mutex<State>(State())

    /// Whether the single coalesced timer is currently armed (false means 0 wakeups/min).
    public var hasArmedTimer: Bool {
        state.withLock { $0.timer != nil }
    }

    /// The exact fire date currently armed on the coalesced timer, if any.
    public var armedFireDate: Date? {
        state.withLock { $0.armedFireDate }
    }

    // MARK: - Initializers

    public init(
        storeURL: URL = OhmScheduledTaskStore.defaultStoreURL,
        calendar: Calendar = .current,
        now: @escaping @Sendable () -> Date = Date.init,
        gateRunner: @escaping GateRunner = OhmScheduledTaskStore.runShellGate,
        dispatchHandler: @escaping DispatchHandler = { _ in }
    ) {
        self.storeURL = storeURL
        self.calendar = calendar
        self.now = now
        self.gateRunner = gateRunner
        self.dispatchHandler = dispatchHandler
        self.timerQueue = DispatchQueue(label: "app.ohm.agent.scheduler", qos: .utility)
    }

    deinit {
        let existingTimer = state.withLock { current -> DispatchSourceTimer? in
            let timer = current.timer
            current.timer = nil
            current.armedFireDate = nil
            return timer
        }
        existingTimer?.cancel()
    }

    // MARK: - Actions - CRUD

    /// Loads persisted tasks if present on disk and arms the timer for the earliest due task.
    public func loadIfNeeded() {
        let shouldArm: Date? = state.withLock { current in
            guard !current.loaded else { return nil }
            loadLocked(&current)
            return earliestFireDate(in: current.tasks)
        }
        if let shouldArm {
            armTimer(for: shouldArm)
        }
    }

    /// Returns all tasks sorted by next fire date, then title, then id.
    public func list() -> [OhmScheduledTask] {
        state.withLock { current in
            if !current.loaded { loadLocked(&current) }
            return current.tasks.values.sorted { lhs, rhs in
                switch (lhs.nextRunAt, rhs.nextRunAt) {
                case (let left?, let right?) where left != right:
                    return left < right
                case (_?, nil):
                    return true
                case (nil, _?):
                    return false
                default:
                    let titleOrder = lhs.title.localizedStandardCompare(rhs.title)
                    if titleOrder != .orderedSame { return titleOrder == .orderedAscending }
                    return lhs.id.uuidString < rhs.id.uuidString
                }
            }
        }
    }

    /// Returns the task matching `id`, if present.
    public func task(id: UUID) -> OhmScheduledTask? {
        state.withLock { current in
            if !current.loaded { loadLocked(&current) }
            return current.tasks[id]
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
        let cleanedGate = Self.cleanOptional(gateScript)
        let cleanedWorkspace = Self.cleanOptional(workspacePath)
        let computedNext = enabled ? schedule.nextFireDate(after: reference, calendar: calendar) : nil
        let effectiveEnabled = enabled && (computedNext != nil || !schedule.isOnce)

        let task = OhmScheduledTask(
            id: id,
            title: trimmedTitle,
            prompt: trimmedPrompt,
            schedule: schedule,
            enabled: effectiveEnabled,
            boundThreadID: boundThreadID,
            freshSession: freshSession,
            sendMode: sendMode,
            workspacePath: cleanedWorkspace,
            gateScript: cleanedGate,
            lastRunAt: nil,
            nextRunAt: effectiveEnabled ? computedNext : nil,
            lastStatus: nil
        )

        let (snapshot, nextFire) = try state.withLock { current -> ([OhmScheduledTask], Date?) in
            if !current.loaded { loadLocked(&current) }
            current.tasks[task.id] = task
            let values = Array(current.tasks.values)
            try persist(values)
            return (values, earliestFireDate(in: current.tasks))
        }
        _ = snapshot
        reconcileTimer(with: nextFire)
        return task
    }

    /// Mutates, re-validates, persists, and reschedules an existing task.
    @discardableResult
    public func update(id: UUID, _ mutate: (inout OhmScheduledTask) -> Void) throws -> OhmScheduledTask {
        let reference = now()
        let (updated, nextFire) = try state.withLock { current -> (OhmScheduledTask, Date?) in
            if !current.loaded { loadLocked(&current) }
            guard let existing = current.tasks[id] else { throw OhmScheduledTaskError.notFound(id) }
            var candidate = existing
            mutate(&candidate)
            candidate = OhmScheduledTask(
                id: existing.id,
                title: candidate.title.trimmingCharacters(in: .whitespacesAndNewlines),
                prompt: candidate.prompt.trimmingCharacters(in: .whitespacesAndNewlines),
                schedule: candidate.schedule,
                enabled: candidate.enabled,
                boundThreadID: candidate.boundThreadID,
                freshSession: candidate.freshSession,
                sendMode: candidate.sendMode,
                workspacePath: Self.cleanOptional(candidate.workspacePath),
                gateScript: Self.cleanOptional(candidate.gateScript),
                lastRunAt: candidate.lastRunAt,
                nextRunAt: candidate.nextRunAt,
                lastStatus: candidate.lastStatus
            )
            guard !candidate.title.isEmpty else { throw OhmScheduledTaskError.emptyTitle }
            guard !candidate.prompt.isEmpty else { throw OhmScheduledTaskError.emptyPrompt }
            try candidate.schedule.validate()

            if !candidate.enabled {
                candidate.nextRunAt = nil
            } else if existing.schedule != candidate.schedule || !existing.enabled || candidate.nextRunAt == nil {
                candidate.nextRunAt = candidate.schedule.nextFireDate(after: reference, calendar: calendar)
                if candidate.schedule.isOnce && candidate.nextRunAt == nil {
                    candidate.enabled = false
                }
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
    public func pause(id: UUID) throws -> OhmScheduledTask {
        try update(id: id) { task in
            task.enabled = false
            task.nextRunAt = nil
        }
    }

    /// Re-enables a task and computes its next fire date from now.
    @discardableResult
    public func resume(id: UUID) throws -> OhmScheduledTask {
        let reference = now()
        return try update(id: id) { task in
            task.enabled = true
            task.nextRunAt = task.schedule.nextFireDate(after: reference, calendar: calendar)
            if task.schedule.isOnce && task.nextRunAt == nil {
                task.enabled = false
            }
        }
    }

    /// Deletes a task. Removes `schedules.json` if it was the last task.
    public func delete(id: UUID) throws {
        let nextFire = try state.withLock { current -> Date? in
            if !current.loaded { loadLocked(&current) }
            guard current.tasks.removeValue(forKey: id) != nil else {
                throw OhmScheduledTaskError.notFound(id)
            }
            try persist(Array(current.tasks.values))
            return earliestFireDate(in: current.tasks)
        }
        reconcileTimer(with: nextFire)
    }

    // MARK: - Actions - Execution

    /// Executes a task immediately, honoring `gateScript` and advancing its schedule like a timed fire.
    @discardableResult
    public func runNow(id: UUID) async throws -> OhmScheduledTaskStatus {
        let task: OhmScheduledTask = try state.withLock { current in
            if !current.loaded { loadLocked(&current) }
            guard let found = current.tasks[id] else { throw OhmScheduledTaskError.notFound(id) }
            return found
        }
        return await execute(task: task, manual: true)
    }

    /// Cancels any armed timer without deleting tasks (e.g. during shutdown).
    public func stopTimer() {
        let existingTimer = state.withLock { current -> DispatchSourceTimer? in
            let timer = current.timer
            current.timer = nil
            current.armedFireDate = nil
            return timer
        }
        existingTimer?.cancel()
    }

    /// Default shell pre-check runner: executes `/bin/sh -c <script>` and returns true iff exit status is 0.
    public static func runShellGate(script: String, workspacePath: String?) async -> Bool {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/bin/sh")
                process.arguments = ["-c", script]
                if let workspacePath {
                    var isDir: ObjCBool = false
                    if FileManager.default.fileExists(atPath: workspacePath, isDirectory: &isDir), isDir.boolValue {
                        process.currentDirectoryURL = URL(fileURLWithPath: workspacePath)
                    }
                }
                process.standardInput = FileHandle.nullDevice
                process.standardOutput = FileHandle.nullDevice
                process.standardError = FileHandle.nullDevice

                let finished = Mutex<Bool>(false)
                let timeoutTask = Task.detached(priority: .utility) {
                    try? await Task.sleep(for: .seconds(defaultGateTimeout))
                    guard !Task.isCancelled else { return }
                    if finished.withLock({ !$0 }) && process.isRunning {
                        process.terminate()
                    }
                }

                process.terminationHandler = { proc in
                    timeoutTask.cancel()
                    let first = finished.withLock { value -> Bool in
                        guard !value else { return false }
                        value = true
                        return true
                    }
                    if first {
                        continuation.resume(returning: proc.terminationStatus == 0)
                    }
                }

                do {
                    try process.run()
                } catch {
                    timeoutTask.cancel()
                    let first = finished.withLock { value -> Bool in
                        guard !value else { return false }
                        value = true
                        return true
                    }
                    if first {
                        continuation.resume(returning: false)
                    }
                }
            }
        }
    }

    // MARK: - Actions - Timer & Persistence

    private func reconcileTimer(with earliest: Date?) {
        let oldTimer = state.withLock { current -> DispatchSourceTimer? in
            let timer = current.timer
            current.timer = nil
            current.armedFireDate = nil
            return timer
        }
        oldTimer?.cancel()
        if let earliest {
            armTimer(for: earliest)
        }
    }

    private func armTimer(for fireDate: Date) {
        let delay = max(0, fireDate.timeIntervalSince(now()))
        let timer = DispatchSource.makeTimerSource(queue: timerQueue)
        timer.schedule(deadline: .now() + delay, repeating: .never, leeway: .milliseconds(50))
        timer.setEventHandler { [weak self] in
            self?.handleTimerFired()
        }

        let replaced = state.withLock { current -> DispatchSourceTimer? in
            let previous = current.timer
            current.timer = timer
            current.armedFireDate = fireDate
            return previous
        }
        replaced?.cancel()
        timer.resume()
    }

    private func handleTimerFired() {
        let reference = now()
        let (dueTasks, nextFutureDate) = state.withLock { current -> ([OhmScheduledTask], Date?) in
            guard current.loaded else { return ([], nil) }
            // Clear the fired one-shot timer before computing the next wakeup.
            current.timer = nil
            current.armedFireDate = nil

            var due: [OhmScheduledTask] = []
            for id in current.tasks.keys {
                guard let task = current.tasks[id],
                    task.enabled,
                    let next = task.nextRunAt,
                    next <= reference,
                    !current.inFlightIDs.contains(id)
                else { continue }
                current.inFlightIDs.insert(id)
                due.append(task)
            }

            // While due tasks execute, arm only for remaining non-in-flight tasks.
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
                await self.execute(task: task, manual: false)
            }
        }
    }

    @discardableResult
    private func execute(task: OhmScheduledTask, manual: Bool) async -> OhmScheduledTaskStatus {
        let hasGate = task.gateScript != nil
        let gatePassed: Bool
        if let script = task.gateScript {
            gatePassed = await gateRunner(script, task.workspacePath)
        } else {
            gatePassed = true
        }

        var gate = ScheduledTaskDispatchGate()
        gate.evaluate(
            enabled: manual ? true : task.enabled,
            isOnce: task.schedule.isOnce,
            hasGateScript: hasGate,
            gatePassed: gatePassed
        )

        let finishedStatus: OhmScheduledTaskStatus
        if !gate.fires {
            finishedStatus = .skippedByGate
        } else if !gate.dispatchesLLM {
            finishedStatus = .skippedByGate
        } else {
            do {
                try await dispatchHandler(task)
                finishedStatus = .succeeded
            } catch {
                finishedStatus = .failed
            }
        }

        let reference = now()
        let nextFire = state.withLock { current -> Date? in
            current.inFlightIDs.remove(task.id)
            guard var stored = current.tasks[task.id] else {
                return earliestFireDate(in: current.tasks)
            }
            stored.lastRunAt = reference
            stored.lastStatus = finishedStatus
            if !manual {
                if !gate.enabledAfter {
                    stored.enabled = false
                    stored.nextRunAt = nil
                } else {
                    stored.nextRunAt = stored.schedule.nextFireDate(after: reference, calendar: calendar)
                }
            } else if stored.schedule.isOnce && gate.fires {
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
        tasks.values
            .filter(\.enabled)
            .compactMap(\.nextRunAt)
            .min()
    }

    private func loadLocked(_ current: inout State) {
        current.loaded = true
        guard FileManager.default.fileExists(atPath: storeURL.path),
            let data = try? Data(contentsOf: storeURL)
        else { return }
        let decoder = Self.makeDecoder()
        guard let decoded = try? decoder.decode([OhmScheduledTask].self, from: data) else { return }
        let reference = now()
        for var task in decoded {
            if task.enabled && task.nextRunAt == nil {
                task.nextRunAt = task.schedule.nextFireDate(after: reference, calendar: calendar)
                if task.schedule.isOnce && task.nextRunAt == nil {
                    task.enabled = false
                }
            }
            current.tasks[task.id] = task
        }
    }

    private func persist(_ tasks: [OhmScheduledTask]) throws {
        let fm = FileManager.default
        if tasks.isEmpty {
            if fm.fileExists(atPath: storeURL.path) {
                try fm.removeItem(at: storeURL)
            }
            return
        }

        let directoryURL = storeURL.deletingLastPathComponent()
        if !fm.fileExists(atPath: directoryURL.path) {
            try fm.createDirectory(at: directoryURL, withIntermediateDirectories: true)
            _ = chmod(directoryURL.path, 0o700)
        }

        let sorted = tasks.sorted { $0.id.uuidString < $1.id.uuidString }
        let data = try Self.makeEncoder().encode(sorted)
        try Self.writeAtomicPrivate(data, to: storeURL)
    }

    private static func writeAtomicPrivate(_ data: Data, to destination: URL) throws {
        let tempURL = destination.deletingLastPathComponent()
            .appendingPathComponent(".\(destination.lastPathComponent).\(UUID().uuidString).tmp")
        let fd = Darwin.open(tempURL.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard fd >= 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        var closed = false
        defer {
            if !closed { _ = Darwin.close(fd) }
        }
        try data.withUnsafeBytes { rawBuffer in
            guard let base = rawBuffer.baseAddress else { return }
            var written = 0
            while written < rawBuffer.count {
                let count = Darwin.write(fd, base.advanced(by: written), rawBuffer.count - written)
                if count < 0 {
                    if errno == EINTR { continue }
                    let err = errno
                    _ = Darwin.unlink(tempURL.path)
                    throw NSError(domain: NSPOSIXErrorDomain, code: Int(err))
                }
                written += count
            }
        }
        _ = Darwin.fsync(fd)
        _ = Darwin.close(fd)
        closed = true
        if Darwin.rename(tempURL.path, destination.path) != 0 {
            let err = errno
            _ = Darwin.unlink(tempURL.path)
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(err))
        }
        _ = Darwin.chmod(destination.path, 0o600)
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
            if let date = iso8601Formatter(fractionalSeconds: true).date(from: string) {
                return date
            }
            if let date = iso8601Formatter(fractionalSeconds: false).date(from: string) {
                return date
            }
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Invalid ISO-8601 date string: \(string)"
            )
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
