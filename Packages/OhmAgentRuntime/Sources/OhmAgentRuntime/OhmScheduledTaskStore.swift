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
    case skipped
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
    case webhook(OhmWebhookSchedule)

    public var webhook: OhmWebhookSchedule? {
        if case .webhook(let hook) = self { return hook }
        return nil
    }

    // MARK: - Static Variables

    public static let minimumIntervalSeconds = 60

    // MARK: - Actions - Calculation

    /// Validates schedule bounds before persistence or arming.
    public func validate() throws {
        switch self {
        case .interval(let everySeconds):
            guard everySeconds >= Self.minimumIntervalSeconds else {
                throw OhmScheduledTaskError.invalidSchedule(
                    "Interval must be at least \(Self.minimumIntervalSeconds) seconds.")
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
        case .webhook(let hook): try hook.validate()
        case .once:
            break
        }
    }

    /// Returns the next fire date strictly after `reference`, using `calendar` for timezone and DST rules.
    public func nextFireDate(after reference: Date, calendar: Calendar = .current) -> Date? {
        switch self {
        case .interval(let everySeconds):
            guard everySeconds >= Self.minimumIntervalSeconds else { return nil }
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
        case .webhook: return nil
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
    public var providerID: String?
    public var modelID: String?
    public var effortID: String?
    public var workspacePath: String?
    public var gateCommand: String?
    public var gateTimeoutSeconds: Int
    public var skipIfBusy: Bool
    public var lastRunAt: Date?
    public var nextRunAt: Date?
    public var lastStatus: OhmScheduledTaskStatus?
    public var lastStatusNote: String?
    public var lastError: String?

    private enum LegacyCodingKeys: String, CodingKey {
        case gateScript
    }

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
        providerID: String? = nil,
        modelID: String? = nil,
        effortID: String? = nil,
        gateCommand: String? = nil,
        gateTimeoutSeconds: Int = 30,
        skipIfBusy: Bool = false,
        workspacePath: String? = nil,
        lastRunAt: Date? = nil,
        nextRunAt: Date? = nil,
        lastStatus: OhmScheduledTaskStatus? = nil,
        lastStatusNote: String? = nil,
        lastError: String? = nil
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
        self.providerID = providerID
        self.modelID = modelID
        self.effortID = effortID
        self.gateCommand = gateCommand
        self.gateTimeoutSeconds = ScheduledTaskGatePolicy().timeout(seconds: gateTimeoutSeconds)
        self.skipIfBusy = skipIfBusy
        self.workspacePath = workspacePath
        self.lastRunAt = lastRunAt
        self.nextRunAt = nextRunAt
        self.lastStatus = lastStatus
        self.lastStatusNote = lastStatusNote
        self.lastError = lastError
    }

    public init(from decoder: Decoder) throws {
        let legacy = try decoder.container(keyedBy: LegacyCodingKeys.self)
        if let rawGate = try legacy.decodeIfPresent(String.self, forKey: .gateScript),
            !rawGate.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        {
            throw DecodingError.dataCorruptedError(
                forKey: .gateScript, in: legacy, debugDescription: OhmScheduledTaskStore.legacyGateDisabledNote)
        }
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
        providerID = try c.decodeIfPresent(String.self, forKey: .providerID)
        modelID = try c.decodeIfPresent(String.self, forKey: .modelID)
        effortID = try c.decodeIfPresent(String.self, forKey: .effortID)
        gateCommand = try c.decodeIfPresent(String.self, forKey: .gateCommand)
        gateTimeoutSeconds = ScheduledTaskGatePolicy().timeout(
            seconds: try c.decodeIfPresent(Int.self, forKey: .gateTimeoutSeconds) ?? 30)
        skipIfBusy = try c.decodeIfPresent(Bool.self, forKey: .skipIfBusy) ?? false
        workspacePath = try c.decodeIfPresent(String.self, forKey: .workspacePath)
        lastRunAt = try c.decodeIfPresent(Date.self, forKey: .lastRunAt)
        nextRunAt = try c.decodeIfPresent(Date.self, forKey: .nextRunAt)
        lastStatus = try c.decodeIfPresent(OhmScheduledTaskStatus.self, forKey: .lastStatus)
        lastStatusNote = try c.decodeIfPresent(String.self, forKey: .lastStatusNote)
        lastError = try c.decodeIfPresent(String.self, forKey: .lastError)
        try validateGate()
        try schedule.validate()
    }

    func validateGate() throws {
        guard let gateCommand else { return }
        guard !gateCommand.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !gateCommand.utf8.contains(0),
            workspacePath.map({ $0.hasPrefix("/") && !$0.utf8.contains(0) }) ?? true
        else { throw OhmScheduledTaskError.invalidSchedule("Invalid gate command or workspace.") }
    }

    public struct ModelSelection: Sendable, Equatable {
        public let providerID: String?
        public let modelID: String?
        public let effortID: String?

        public init(providerID: String? = nil, modelID: String? = nil, effortID: String? = nil) {
            self.providerID = providerID
            self.modelID = modelID
            self.effortID = effortID
        }
    }

    /// Validates an optional provider/model/effort choice against available providers.
    /// Passing `model: "default"` clears the saved choice.
    public static func resolveModel(
        provider rawProvider: String?,
        model rawModel: String?,
        effort rawEffort: String?,
        existing: OhmScheduledTask? = nil,
        in providers: [AgentOrchestratorProviderInfo]
    ) throws -> ModelSelection {
        func nonEmpty(_ value: String?) -> String? {
            guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
                return nil
            }
            return trimmed
        }
        let requestedProvider = nonEmpty(rawProvider)
        let requestedModel = nonEmpty(rawModel)
        let requestedEffort = nonEmpty(rawEffort)
        if requestedModel?.lowercased() == "default"
            || (requestedModel == nil && requestedProvider?.lowercased() == "default")
        {
            return .init()
        }
        guard requestedProvider != nil || requestedModel != nil || requestedEffort != nil else {
            return .init(providerID: existing?.providerID, modelID: existing?.modelID, effortID: existing?.effortID)
        }
        let ready = providers.filter(\.isReady)
        let chosenProvider: AgentOrchestratorProviderInfo
        if let requestedProvider {
            let lower = requestedProvider.lowercased()
            guard
                let match = providers.first(where: {
                    $0.id.lowercased() == lower
                        || $0.label.localizedCaseInsensitiveCompare(requestedProvider) == .orderedSame
                })
            else {
                let names = ready.map(\.id).joined(separator: ", ")
                let suffix = names.isEmpty ? "" : " Available: \(names)."
                throw OhmScheduledTaskError.invalidSchedule("Unknown provider '\(requestedProvider)'.\(suffix)")
            }
            guard match.isReady else {
                throw OhmScheduledTaskError.invalidSchedule("Provider '\(match.label)' is not ready.")
            }
            chosenProvider = match
        } else if let requestedModel {
            let matchesModel: (AgentOrchestratorProviderInfo) -> Bool = { provider in
                provider.models.contains {
                    $0.id == requestedModel || $0.label.localizedCaseInsensitiveCompare(requestedModel) == .orderedSame
                }
            }
            if let existingID = existing?.providerID,
                let current = ready.first(where: { $0.id == existingID && matchesModel($0) })
            {
                chosenProvider = current
            } else {
                let candidates = ready.filter(matchesModel)
                guard candidates.count == 1, let match = candidates.first else {
                    if candidates.count > 1 {
                        let names = candidates.map(\.id).joined(separator: ", ")
                        throw OhmScheduledTaskError.invalidSchedule(
                            "Model '\(requestedModel)' matches multiple providers (\(names)). Specify provider.")
                    }
                    throw OhmScheduledTaskError.invalidSchedule("Unknown model '\(requestedModel)'.")
                }
                chosenProvider = match
            }
        } else {
            guard let existingID = existing?.providerID,
                let current = providers.first(where: { $0.id == existingID })
            else {
                throw OhmScheduledTaskError.invalidSchedule("Specify provider and model when setting effort.")
            }
            guard current.isReady else {
                throw OhmScheduledTaskError.invalidSchedule("Provider '\(current.label)' is not ready.")
            }
            chosenProvider = current
        }

        let chosenModel: AgentOrchestratorModelInfo?
        if let requestedModel {
            guard
                let match = chosenProvider.models.first(where: {
                    $0.id == requestedModel || $0.label.localizedCaseInsensitiveCompare(requestedModel) == .orderedSame
                })
            else {
                throw OhmScheduledTaskError.invalidSchedule(
                    "Unknown model '\(requestedModel)' for \(chosenProvider.label).")
            }
            chosenModel = match
        } else if requestedProvider == nil, let existingModelID = existing?.modelID {
            chosenModel = chosenProvider.models.first { $0.id == existingModelID }
        } else {
            chosenModel = chosenProvider.models.first(where: \.isDefault) ?? chosenProvider.models.first
        }

        let resolvedEffort: String?
        if let requestedEffort {
            guard let chosenModel, !chosenModel.efforts.isEmpty else {
                throw OhmScheduledTaskError.invalidSchedule(
                    "Model '\(chosenModel?.label ?? requestedModel ?? chosenProvider.label)' has no effort options.")
            }
            let lower = requestedEffort.lowercased()
            guard
                let match = chosenModel.efforts.first(where: {
                    $0.id.lowercased() == lower
                        || $0.label.localizedCaseInsensitiveCompare(requestedEffort) == .orderedSame
                })
            else {
                let names = chosenModel.efforts.map(\.id).joined(separator: ", ")
                throw OhmScheduledTaskError.invalidSchedule(
                    "Unknown effort '\(requestedEffort)' for \(chosenModel.label). Available: \(names).")
            }
            resolvedEffort = match.id
        } else {
            resolvedEffort = chosenModel?.defaultEffort
        }
        return .init(providerID: chosenProvider.id, modelID: chosenModel?.id, effortID: resolvedEffort)
    }
}

// MARK: - Store

/// Zero-idle scheduled task store backed by a single coalesced `DispatchSourceTimer`.
///
/// No directory or file is created on disk when zero tasks exist, and no timer is armed
/// when zero enabled tasks have a pending `nextRunAt`.
public final class OhmScheduledTaskStore: Sendable {
    // MARK: - Types

    public typealias DispatchHandler = @Sendable (_ task: OhmScheduledTask) async throws -> Void
    public typealias DeliveryHandler = @Sendable (_ task: OhmScheduledTask) async throws -> Bool

    private struct LossyTask: Decodable {
        let task: OhmScheduledTask?
        init(from decoder: Decoder) throws { task = try? OhmScheduledTask(from: decoder) }
    }

    private struct State {
        var server: OhmScheduledWebhookServer?
        var stopped = false
        var loaded = false
        var tasks: [UUID: OhmScheduledTask] = [:]
        var waitingByThread: [UUID: [OhmScheduledTask]] = [:]
        var timer: DispatchSourceTimer?
        var armedFireDate: Date?
        var inFlightIDs: Set<UUID> = []
        var onChange: (@Sendable () -> Void)?
    }

    // MARK: - Static Variables

    public static let tasksChanged = Notification.Name("OhmScheduledTasksChanged")
    public static let legacyGateDisabledNote = "legacy shell gate scripts are disabled"
    private static let deliveryFailedNote = "Scheduled task delivery failed."
    public static let defaultStoreURL: URL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/Ohm/Ask/schedules.json")

    // MARK: - Variables

    public let storeURL: URL
    private let calendar: Calendar
    private let now: @Sendable () -> Date
    private let deliveryHandler: DeliveryHandler
    private let preflight: DispatchHandler
    public var webhookServer: OhmScheduledWebhookServer? { state.withLock { $0.server } }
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
        dispatchHandler: @escaping DispatchHandler = { _ in }
    ) {
        self.storeURL = storeURL
        self.calendar = calendar
        self.now = now
        self.preflight = { _ in }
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
        preflight: @escaping DispatchHandler = { _ in },
        delivering: @escaping DeliveryHandler
    ) {
        self.storeURL = storeURL
        self.calendar = calendar
        self.now = now
        self.preflight = preflight
        self.deliveryHandler = delivering
        self.timerQueue = DispatchQueue(label: "app.ohm.agent.scheduler", qos: .utility)
    }

    deinit { stopTimer() }

    // MARK: - Actions - CRUD

    /// Installs a callback invoked after any persisted task set mutation or timer delivery.
    public func setChangeHandler(_ handler: (@Sendable () -> Void)?) {
        state.withLock { $0.onChange = handler }
    }

    private func notifyChange() {
        let handler = state.withLock { $0.onChange }
        handler?()
        NotificationCenter.default.post(name: Self.tasksChanged, object: nil)
    }

    /// Loads persisted tasks if present on disk and arms the timer for the earliest due task.
    public func loadIfNeeded() {
        let hasTasks = state.withLock { current in
            if !current.loaded { loadLocked(&current) }
            current.stopped = false
            return !current.tasks.isEmpty
        }
        reconcile()
        if hasTasks { notifyChange() }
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
            return Self.sorted(
                current.tasks.values.filter {
                    Self.isAuthorized($0, ownerThreadID: ownerThreadID, ownerSpaceID: ownerSpaceID)
                })
        }
    }

    /// Returns every persisted task regardless of thread or Space owner, sorted by next fire date, then title, then id.
    public func allTasks() -> [OhmScheduledTask] {
        state.withLock { current in
            if !current.loaded { loadLocked(&current) }
            return Self.sorted(current.tasks.values)
        }
    }

    /// Returns enabled waiting tasks bound to `threadID` (one-shot timers and same-chat watchers) in O(1) without
    /// copying or sorting the full task store.
    public func activeWaitingTasks(for threadID: UUID) -> [OhmScheduledTask] {
        state.withLock { current in
            if !current.loaded { loadLocked(&current) }
            return current.waitingByThread[threadID] ?? []
        }
    }

    private static func trimmedNonEmpty(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return trimmed
    }

    private static func sorted(_ tasks: some Sequence<OhmScheduledTask>) -> [OhmScheduledTask] {
        tasks.sorted { lhs, rhs in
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

    /// Accept the editable fields only. The store owns run history and the first fire date.
    @discardableResult
    public func create(_ draft: OhmScheduledTask) throws -> OhmScheduledTask {
        try create(
            id: draft.id, title: draft.title, prompt: draft.prompt, schedule: draft.schedule, enabled: draft.enabled,
            boundThreadID: draft.boundThreadID, ownerThreadID: draft.ownerThreadID, ownerSpaceID: draft.ownerSpaceID,
            freshSession: draft.freshSession, sendMode: draft.sendMode,
            providerID: draft.providerID, modelID: draft.modelID, effortID: draft.effortID,
            gateCommand: draft.gateCommand,
            gateTimeoutSeconds: draft.gateTimeoutSeconds, skipIfBusy: draft.skipIfBusy,
            workspacePath: draft.workspacePath)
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
        providerID: String? = nil,
        modelID: String? = nil,
        effortID: String? = nil,
        gateCommand: String? = nil,
        gateTimeoutSeconds: Int = 30,
        skipIfBusy: Bool = false,
        workspacePath: String? = nil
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
            freshSession: freshSession, sendMode: sendMode,
            providerID: Self.trimmedNonEmpty(providerID), modelID: Self.trimmedNonEmpty(modelID),
            effortID: Self.trimmedNonEmpty(effortID), gateCommand: gateCommand,
            gateTimeoutSeconds: gateTimeoutSeconds, skipIfBusy: skipIfBusy, workspacePath: workspacePath,
            lastRunAt: nil, nextRunAt: effectiveEnabled ? computedNext : nil, lastStatus: nil)

        try state.withLock { current in
            if !current.loaded { loadLocked(&current) }
            guard current.tasks[task.id] == nil else { throw OhmScheduledTaskError.unauthorized(task.id) }
            try task.validateGate()
            try persist(Array(current.tasks.values) + [task])
            current.tasks[task.id] = task
            rebuildWaitingIndexLocked(&current)
        }
        reconcile()
        notifyChange()
        return task
    }

    /// Mutates, re-validates, persists, and reschedules an existing task after checking ownership.
    @discardableResult
    public func update(
        id: UUID, ownerThreadID: UUID? = nil, ownerSpaceID: UUID? = nil,
        _ mutate: (inout OhmScheduledTask) throws -> Void
    ) throws -> OhmScheduledTask {
        let reference = now()
        let updated = try state.withLock { current -> OhmScheduledTask in
            if !current.loaded { loadLocked(&current) }
            guard let existing = current.tasks[id] else { throw OhmScheduledTaskError.notFound(id) }
            guard Self.isAuthorized(existing, ownerThreadID: ownerThreadID, ownerSpaceID: ownerSpaceID) else {
                throw OhmScheduledTaskError.unauthorized(id)
            }
            var candidate = existing
            try mutate(&candidate)
            candidate = OhmScheduledTask(
                id: existing.id,
                title: candidate.title.trimmingCharacters(in: .whitespacesAndNewlines),
                prompt: candidate.prompt.trimmingCharacters(in: .whitespacesAndNewlines),
                schedule: candidate.schedule, enabled: candidate.enabled,
                boundThreadID: candidate.boundThreadID, ownerThreadID: existing.ownerThreadID,
                ownerSpaceID: existing.ownerSpaceID, freshSession: candidate.freshSession,
                sendMode: candidate.sendMode,
                providerID: Self.trimmedNonEmpty(candidate.providerID),
                modelID: Self.trimmedNonEmpty(candidate.modelID),
                effortID: Self.trimmedNonEmpty(candidate.effortID),
                gateCommand: candidate.gateCommand,
                gateTimeoutSeconds: candidate.gateTimeoutSeconds,
                skipIfBusy: candidate.skipIfBusy, workspacePath: candidate.workspacePath,
                lastRunAt: candidate.lastRunAt, nextRunAt: candidate.nextRunAt, lastStatus: candidate.lastStatus,
                lastStatusNote: candidate.lastStatusNote, lastError: candidate.lastError)
            guard !candidate.title.isEmpty else { throw OhmScheduledTaskError.emptyTitle }
            guard !candidate.prompt.isEmpty else { throw OhmScheduledTaskError.emptyPrompt }
            try candidate.schedule.validate()
            try candidate.validateGate()

            if !candidate.enabled {
                candidate.nextRunAt = nil
            } else if existing.schedule != candidate.schedule || !existing.enabled || candidate.nextRunAt == nil {
                candidate.nextRunAt = candidate.schedule.nextFireDate(after: reference, calendar: calendar)
                if candidate.schedule.isOnce && candidate.nextRunAt == nil { candidate.enabled = false }
            }
            try persist(current.tasks.values.filter { $0.id != id } + [candidate])
            current.tasks[id] = candidate
            rebuildWaitingIndexLocked(&current)
            return candidate
        }
        reconcile()
        notifyChange()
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
        try state.withLock { current in
            if !current.loaded { loadLocked(&current) }
            guard let existing = current.tasks[id] else { throw OhmScheduledTaskError.notFound(id) }
            guard Self.isAuthorized(existing, ownerThreadID: ownerThreadID, ownerSpaceID: ownerSpaceID) else {
                throw OhmScheduledTaskError.unauthorized(id)
            }
            try persist(current.tasks.values.filter { $0.id != id })
            current.tasks.removeValue(forKey: id)
            rebuildWaitingIndexLocked(&current)
        }
        reconcile()
        notifyChange()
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
        guard let claimed else { return .skipped }
        return await executeClaimed(task: claimed, manual: true)
    }

    /// Disarms all triggers, including late completions during shutdown.
    public func stopTimer() {
        state.withLock { current in
            current.stopped = true
            current.timer?.cancel()
            current.timer = nil
            current.armedFireDate = nil
            current.server?.stop()
            current.server = nil
        }
    }

    // MARK: - Actions - Tool replies

    public func webhookURL(for task: OhmScheduledTask, publicBase: URL? = nil) -> URL? {
        guard let hook = task.schedule.webhook else { return nil }
        let base =
            publicBase ?? webhookServer?.localBaseURL ?? URL(
                string: "http://127.0.0.1:\(OhmScheduledWebhookServer.defaultPort)")!
        return hook.url(base: base, id: task.id)
    }

    public func reply(for task: OhmScheduledTask, publicBase: URL? = nil) -> [String: Any] {
        var result = OhmJSON.object(task) as? [String: Any] ?? [:]
        result["nextRunAt"] = task.nextRunAt?.ISO8601Format()
        result["lastRunAt"] = task.lastRunAt?.ISO8601Format()
        if let local = webhookURL(for: task) {
            result["localWebhookUrl"] = local.absoluteString
            result["webhookUrl"] = webhookURL(for: task, publicBase: publicBase)?.absoluteString
            result["isPubliclyReachable"] = task.enabled && webhookServer != nil && publicBase != nil
        }
        return result
    }

    // MARK: - Actions - Triggers

    private func reconcile() {
        state.withLock { current in
            guard !current.stopped else { return }
            if current.tasks.values.contains(where: { $0.enabled && $0.schedule.webhook != nil }) {
                if current.server == nil {
                    current.server = OhmScheduledWebhookServer { [weak self] request in
                        self?.receive(request) ?? .missing
                    }
                }
            } else {
                current.server?.stop()
                current.server = nil
            }
            let next = current.tasks.values.filter { $0.enabled && !current.inFlightIDs.contains($0.id) }.compactMap(
                \.nextRunAt
            ).min()
            guard current.armedFireDate != next else { return }
            current.timer?.cancel()
            current.timer = nil
            current.armedFireDate = next
            guard let next else { return }
            let timer = DispatchSource.makeTimerSource(queue: timerQueue)
            timer.schedule(
                deadline: .now() + max(0, next.timeIntervalSince(now())), repeating: .never, leeway: .milliseconds(50))
            timer.setEventHandler { [weak self] in self?.handleTimerFired() }
            current.timer = timer
            timer.resume()
        }
    }

    private func receive(_ request: OhmScheduledWebhookServer.Request) -> OhmScheduledWebhookServer.Response {
        guard var task = state.withLock({ $0.tasks[request.id] }), task.enabled, var hook = task.schedule.webhook else {
            return .missing
        }
        let response = hook.accept(request, now: now())
        guard response == .accepted else { return response }
        return state.withLock { current in
            guard !current.stopped, current.tasks[request.id] == task else { return .unavailable }
            guard !current.inFlightIDs.contains(request.id) else { return .unavailable }
            task.schedule = .webhook(hook)
            if hook.dedupe != nil {
                do { try persist(current.tasks.values.filter { $0.id != request.id } + [task]) } catch {
                    return .unavailable
                }
            }
            current.tasks[request.id] = task
            rebuildWaitingIndexLocked(&current)
            current.inFlightIDs.insert(request.id)
            Task { [task, hook] in
                await self.executeClaimed(task: task, manual: false, event: hook.reference(for: request))
            }
            return .accepted
        }
    }

    private func handleTimerFired() {
        let reference = now()
        let dueTasks = state.withLock { current -> [OhmScheduledTask] in
            guard current.loaded, !current.stopped else { return [] }
            current.timer = nil
            current.armedFireDate = nil
            var due: [OhmScheduledTask] = []
            for task in current.tasks.values
            where task.enabled && (task.nextRunAt.map { $0 <= reference } ?? false)
                && current.inFlightIDs.insert(task.id).inserted
            {
                due.append(task)
            }
            return due
        }
        reconcile()
        for task in dueTasks {
            Task { [weak self] in
                guard let self else { return }
                await self.executeClaimed(task: task, manual: false)
            }
        }
    }

    @discardableResult
    private func executeClaimed(task: OhmScheduledTask, manual: Bool, event: String? = nil) async
        -> OhmScheduledTaskStatus
    {
        // Re-check task existence and enabled state immediately before dispatch.
        let liveTask: OhmScheduledTask? = state.withLock { current in
            guard let stored = current.tasks[task.id] else {
                current.inFlightIDs.remove(task.id)
                return nil
            }
            if current.stopped || stored != task || (!manual && !stored.enabled) {
                current.inFlightIDs.remove(task.id)
                return nil
            }
            return stored
        }
        guard let liveTask else {
            reconcile()
            return .skipped
        }

        let finishedStatus: OhmScheduledTaskStatus
        let finishedError: String?
        var skipNote: String?
        do {
            try await preflight(liveTask)
            guard state.withLock({ !$0.stopped && $0.tasks[task.id] == liveTask }) else { throw CancellationError() }
            var wake = liveTask
            let output = try await OhmScheduledTaskGate.run(liveTask)
            if let event { wake.prompt += "\n\n" + event }
            if let output { wake.prompt += "\n\n" + output }
            guard state.withLock({ !$0.stopped && $0.tasks[task.id] == liveTask }) else { throw CancellationError() }
            let delivered = try await deliveryHandler(wake)
            finishedStatus = delivered ? .succeeded : .failed
            finishedError = delivered ? nil : Self.deliveryFailedNote
        } catch let skip as OhmScheduledTaskGate.Skip {
            skipNote = skip.note
            finishedStatus = .skipped
            finishedError = nil
        } catch {
            finishedStatus = .failed
            finishedError = error.localizedDescription.isEmpty ? Self.deliveryFailedNote : error.localizedDescription
        }

        let reference = now()
        state.withLock { current in
            current.inFlightIDs.remove(task.id)
            guard var stored = current.tasks[task.id], stored == liveTask else { return }
            stored.lastRunAt = reference
            stored.lastStatus = finishedStatus
            stored.lastError = finishedError
            stored.lastStatusNote = skipNote ?? finishedError
            let consumeOnce = stored.schedule.isOnce && finishedStatus != .failed
            if !manual || finishedStatus == .skipped {
                if consumeOnce {
                    stored.enabled = false
                    stored.nextRunAt = nil
                } else if stored.schedule.isOnce && finishedStatus == .failed {
                    stored.nextRunAt = nil
                    stored.lastStatusNote = "One-shot task failed: \(finishedError ?? Self.deliveryFailedNote)"
                } else if stored.enabled {
                    stored.nextRunAt = stored.schedule.nextFireDate(after: reference, calendar: calendar)
                }
            } else if consumeOnce {
                stored.enabled = false
                stored.nextRunAt = nil
            }
            current.tasks[task.id] = stored
            rebuildWaitingIndexLocked(&current)
            try? persist(Array(current.tasks.values))
        }
        reconcile()
        notifyChange()
        return finishedStatus
    }

    private func loadLocked(_ current: inout State) {
        current.loaded = true
        guard let data = try? Data(contentsOf: storeURL),
            let decoded = try? Self.makeDecoder().decode([LossyTask].self, from: data)
        else { return }
        let reference = now()
        for var task in decoded.compactMap(\.task) {
            if task.schedule.webhook != nil { task.nextRunAt = nil }
            if task.enabled && task.nextRunAt == nil && !(task.schedule.isOnce && task.lastStatus == .failed) {
                task.nextRunAt = task.schedule.nextFireDate(after: reference, calendar: calendar)
                if task.schedule.isOnce && task.nextRunAt == nil { task.enabled = false }
            }
            current.tasks[task.id] = task
        }
        rebuildWaitingIndexLocked(&current)
    }

    private func rebuildWaitingIndexLocked(_ current: inout State) {
        var index: [UUID: [OhmScheduledTask]] = [:]
        for task in current.tasks.values
        where task.enabled && task.nextRunAt != nil && (task.schedule.isOnce || !task.freshSession) {
            guard let threadID = task.boundThreadID else { continue }
            index[threadID, default: []].append(task)
        }
        for key in index.keys { index[key] = Self.sorted(index[key]!) }
        current.waitingByThread = index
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
        encoder.userInfo[OhmWebhookSchedule.privateStore] = true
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

}
