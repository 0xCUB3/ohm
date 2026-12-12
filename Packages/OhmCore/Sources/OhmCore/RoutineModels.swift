import Foundation

// MARK: - Living Routines Core Models (Two-Tier, Zero State-0 Footprint)

public enum RoutineSchedule: Codable, Sendable, Hashable {
    case manual
    case onBrowserOpen
    case hourly
    case daily(hour: Int, minute: Int)
    case weekdays(hour: Int, minute: Int)
    case whenPageChanges(intervalMinutes: Int, condition: String?)

    public var isScheduled: Bool {
        switch self {
        case .manual, .onBrowserOpen: return false
        case .hourly, .daily, .weekdays, .whenPageChanges: return true
        }
    }

    public var requiresChangeGate: Bool {
        if case .whenPageChanges = self { return true }
        return false
    }

    public var changeCondition: String? {
        if case .whenPageChanges(_, let cond) = self { return cond }
        return nil
    }

    public var displayLabel: String {
        switch self {
        case .manual:
            return "Manual"
        case .onBrowserOpen:
            return "On open"
        case .hourly:
            return "Hourly"
        case .daily(let hour, let minute):
            return "Daily · \(Self.formatClock(hour: hour, minute: minute))"
        case .weekdays(let hour, let minute):
            return "Weekdays · \(Self.formatClock(hour: hour, minute: minute))"
        case .whenPageChanges(let mins, let condition):
            let cadence = mins >= 60 ? "Every \(max(1, mins / 60))h" : "Every \(max(5, mins))m"
            if let cond = condition, !cond.isEmpty {
                return "On change (\(cond))"
            }
            return "On change · \(cadence)"
        }
    }

    public var shortBadge: String {
        switch self {
        case .manual: return "Manual"
        case .onBrowserOpen: return "On open"
        case .hourly: return "Hourly"
        case .daily(let h, let m): return Self.formatClock(hour: h, minute: m)
        case .weekdays(let h, let m): return "M–F \(Self.formatClock(hour: h, minute: m))"
        case .whenPageChanges: return "On change"
        }
    }

    /// Computes the next deterministic wall-clock fire date after `reference`.
    /// Returns `nil` for manual / on-open schedules so zero timers are scheduled for them.
    public func nextFireDate(after reference: Date, lastRunAt: Date?, calendar: Calendar = .current) -> Date? {
        switch self {
        case .manual, .onBrowserOpen:
            return nil
        case .hourly:
            let base = lastRunAt ?? reference
            let candidate = base.addingTimeInterval(3600)
            return candidate > reference ? candidate : reference.addingTimeInterval(3600)
        case .whenPageChanges(let intervalMinutes, _):
            let clamped = TimeInterval(max(5, min(intervalMinutes, 1440)) * 60)
            let base = lastRunAt ?? reference
            let candidate = base.addingTimeInterval(clamped)
            return candidate > reference ? candidate : reference.addingTimeInterval(clamped)
        case .daily(let hour, let minute):
            let clampedH = max(0, min(23, hour))
            let clampedM = max(0, min(59, minute))
            var comps = DateComponents()
            comps.hour = clampedH
            comps.minute = clampedM
            return calendar.nextDate(after: reference, matching: comps, matchingPolicy: .nextTime)
        case .weekdays(let hour, let minute):
            let clampedH = max(0, min(23, hour))
            let clampedM = max(0, min(59, minute))
            var probe = reference
            for _ in 0..<8 {
                var comps = DateComponents()
                comps.hour = clampedH
                comps.minute = clampedM
                guard let next = calendar.nextDate(after: probe, matching: comps, matchingPolicy: .nextTime) else {
                    return nil
                }
                let weekday = calendar.component(.weekday, from: next) // 1 = Sun, 7 = Sat
                if weekday >= 2 && weekday <= 6 {
                    return next
                }
                probe = next
            }
            return nil
        }
    }

    private static func formatClock(hour: Int, minute: Int) -> String {
        let h = max(0, min(23, hour))
        let m = max(0, min(59, minute))
        let suffix = h >= 12 ? "PM" : "AM"
        let displayH = h % 12 == 0 ? 12 : h % 12
        return m == 0 ? "\(displayH) \(suffix)" : String(format: "%d:%02d %@", displayH, m, suffix)
    }
}

public enum RoutineRunStatus: String, Codable, Sendable, Hashable {
    case idle
    case checking
    case running
    case skippedNoChange
    case succeeded
    case failed
    case pausedAfterFailures

    public var label: String {
        switch self {
        case .idle: return "Ready"
        case .checking: return "Checking…"
        case .running: return "Running…"
        case .skippedNoChange: return "No change"
        case .succeeded: return "Updated"
        case .failed: return "Failed"
        case .pausedAfterFailures: return "Paused after 3 failures"
        }
    }
}

public struct RoutineRunRecord: Identifiable, Codable, Sendable, Hashable {
    public let id: UUID
    public let startedAt: Date
    public let status: RoutineRunStatus
    public let summary: String
    public let changed: Bool
    public let durationMs: Int

    public init(
        id: UUID = UUID(),
        startedAt: Date = Date(),
        status: RoutineRunStatus,
        summary: String,
        changed: Bool = false,
        durationMs: Int = 0
    ) {
        self.id = id
        self.startedAt = startedAt
        self.status = status
        self.summary = summary
        self.changed = changed
        self.durationMs = durationMs
    }
}

/// A Living Routine: a reusable, optionally scheduled or change-gated chat prompt
/// bound to a non-private Space and living thread. Never touches Private Spaces.
public struct OhmRoutine: Identifiable, Codable, Sendable, Hashable {
    public static let maxStoredRuns = 8

    public let id: UUID
    public var title: String
    public var prompt: String
    public var spaceID: UUID
    /// Living Ask thread where routine updates land cleanly.
    public var threadID: UUID
    /// Optional target URLs to check/ground before running (strictly http/https).
    public var targetURLs: [String]
    public var schedule: RoutineSchedule
    public var isEnabled: Bool
    /// Trust ceiling for unattended routine turns (defaults to `.ask` so irreversible submits always wait).
    public var trustCeiling: TrustDialMode
    public var consecutiveFailures: Int
    public var lastRunAt: Date?
    public var lastSummary: String?
    public var lastStatus: RoutineRunStatus
    public var hasUnreadResult: Bool
    public var recentRuns: [RoutineRunRecord]
    public var createdAt: Date
    /// Hash of the last Tier-0 page snapshot so change-gated routines skip LLM calls when nothing changed.
    public var lastContentHash: String?

    public init(
        id: UUID = UUID(),
        title: String,
        prompt: String,
        spaceID: UUID,
        threadID: UUID = UUID(),
        targetURLs: [String] = [],
        schedule: RoutineSchedule = .daily(hour: 8, minute: 0),
        isEnabled: Bool = true,
        trustCeiling: TrustDialMode = .ask,
        consecutiveFailures: Int = 0,
        lastRunAt: Date? = nil,
        lastSummary: String? = nil,
        lastStatus: RoutineRunStatus = .idle,
        hasUnreadResult: Bool = false,
        recentRuns: [RoutineRunRecord] = [],
        createdAt: Date = Date(),
        lastContentHash: String? = nil
    ) {
        self.id = id
        self.title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        self.prompt = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        self.spaceID = spaceID
        self.threadID = threadID
        self.targetURLs = targetURLs.filter { url in
            let lower = url.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return lower.hasPrefix("http://") || lower.hasPrefix("https://")
        }
        self.schedule = schedule
        self.isEnabled = isEnabled
        self.trustCeiling = trustCeiling
        self.consecutiveFailures = consecutiveFailures
        self.lastRunAt = lastRunAt
        self.lastSummary = lastSummary
        self.lastStatus = lastStatus
        self.hasUnreadResult = hasUnreadResult
        self.recentRuns = Array(recentRuns.prefix(Self.maxStoredRuns))
        self.createdAt = createdAt
        self.lastContentHash = lastContentHash
    }

    public func nextFireDate(after now: Date = Date()) -> Date? {
        guard isEnabled else { return nil }
        return schedule.nextFireDate(after: now, lastRunAt: lastRunAt)
    }

    public func relativeLastRunLabel(now: Date = Date()) -> String? {
        guard let lastRunAt else { return nil }
        let elapsed = max(0, now.timeIntervalSince(lastRunAt))
        if elapsed < 60 { return "Just now" }
        let mins = Int(elapsed / 60)
        if mins < 60 { return "\(mins)m ago" }
        let hrs = Int(elapsed / 3600)
        if hrs < 48 { return "\(hrs)h ago" }
        return "\(Int(elapsed / 86400))d ago"
    }
}

/// Zero-LLM natural-language routine detector for seamless in-chat routine creation.
/// Recognizes phrases like "Every morning at 8am ...", "Every weekday at 9:30am ...",
/// "Every hour ...", "Whenever this page changes ...", or "/routine ...".
public struct RoutineDraftSuggestion: Equatable, Sendable {
    public let title: String
    public let prompt: String
    public let schedule: RoutineSchedule
}

public enum RoutinePromptParser {
    public static func detect(in raw: String) -> RoutineDraftSuggestion? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 8 else { return nil }
        let lower = trimmed.lowercased()

        // Explicit slash command: `/routine ...`
        if lower.hasPrefix("/routine ") {
            let body = String(trimmed.dropFirst("/routine ".count)).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !body.isEmpty else { return nil }
            if let nested = detectSchedulePhrase(in: body) {
                return nested
            }
            return RoutineDraftSuggestion(
                title: deriveTitle(from: body),
                prompt: body,
                schedule: .daily(hour: 8, minute: 0)
            )
        }

        return detectSchedulePhrase(in: trimmed)
    }

    private static func detectSchedulePhrase(in text: String) -> RoutineDraftSuggestion? {
        let lower = text.lowercased()

        // 1. Change-gated: "whenever this page changes ..." / "when this page changes ..."
        if let range = lower.range(of: #"^(?:whenever|when)\s+(?:this\s+page|it)\s+changes\b[\s,:-]*"#, options: .regularExpression) {
            let remainder = String(text[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
            let prompt = remainder.isEmpty ? "Summarize what changed on this page since my last check." : remainder
            let cond = extractCondition(from: text)
            return RoutineDraftSuggestion(
                title: deriveTitle(from: prompt),
                prompt: prompt,
                schedule: .whenPageChanges(intervalMinutes: 30, condition: cond)
            )
        }

        // 2. On browser open: "every time i open ohm ..." / "on open ..."
        if let range = lower.range(of: #"^(?:every\s+time\s+i\s+open\s+ohm|when\s+i\s+open\s+ohm|on\s+browser\s+open)\b[\s,:-]*"#, options: .regularExpression) {
            let remainder = String(text[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !remainder.isEmpty else { return nil }
            return RoutineDraftSuggestion(
                title: deriveTitle(from: remainder),
                prompt: remainder,
                schedule: .onBrowserOpen
            )
        }

        // 3. Hourly: "every hour ..." / "hourly ..."
        if let range = lower.range(of: #"^(?:every\s+hour|hourly)\b[\s,:-]*"#, options: .regularExpression) {
            let remainder = String(text[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !remainder.isEmpty else { return nil }
            return RoutineDraftSuggestion(
                title: deriveTitle(from: remainder),
                prompt: remainder,
                schedule: .hourly
            )
        }

        // 4. Weekdays: "every weekday [at 9am] ..."
        if let range = lower.range(of: #"^every\s+weekday(?:\s+at\s+(\d{1,2})(?::(\d{2}))?\s*(am|pm)?)?\b[\s,:-]*"#, options: .regularExpression) {
            let prefix = String(lower[range])
            let (h, m) = parseTime(in: prefix, defaultHour: 9, defaultMinute: 0)
            let remainder = String(text[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !remainder.isEmpty else { return nil }
            return RoutineDraftSuggestion(
                title: deriveTitle(from: remainder),
                prompt: remainder,
                schedule: .weekdays(hour: h, minute: m)
            )
        }

        // 5. Daily / Morning / Evening: "every morning [at 8am] ...", "every day [at 8:30am] ...", "daily [at ...] ..."
        if let range = lower.range(of: #"^(?:every\s+(?:morning|day|evening|night)|daily)(?:\s+at\s+(\d{1,2})(?::(\d{2}))?\s*(am|pm)?)?\b[\s,:-]*"#, options: .regularExpression) {
            let prefix = String(lower[range])
            let defaultH = prefix.contains("evening") || prefix.contains("night") ? 18 : 8
            let (h, m) = parseTime(in: prefix, defaultHour: defaultH, defaultMinute: 0)
            let remainder = String(text[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !remainder.isEmpty else { return nil }
            return RoutineDraftSuggestion(
                title: deriveTitle(from: remainder),
                prompt: remainder,
                schedule: .daily(hour: h, minute: m)
            )
        }

        return nil
    }

    private static func parseTime(in phrase: String, defaultHour: Int, defaultMinute: Int) -> (Int, Int) {
        guard let regex = try? NSRegularExpression(pattern: #"at\s+(\d{1,2})(?::(\d{2}))?\s*(am|pm)?"#),
              let match = regex.firstMatch(in: phrase, range: NSRange(phrase.startIndex..., in: phrase)),
              let hRange = Range(match.range(at: 1), in: phrase),
              var hour = Int(phrase[hRange]) else {
            return (defaultHour, defaultMinute)
        }
        let minute: Int = {
            if let mRange = Range(match.range(at: 2), in: phrase), let m = Int(phrase[mRange]) {
                return max(0, min(59, m))
            }
            return 0
        }()
        if let apRange = Range(match.range(at: 3), in: phrase) {
            let ap = phrase[apRange]
            if ap == "pm" && hour < 12 { hour += 12 }
            if ap == "am" && hour == 12 { hour = 0 }
        }
        return (max(0, min(23, hour)), minute)
    }

    private static func extractCondition(from text: String) -> String? {
        let lower = text.lowercased()
        if let range = lower.range(of: #"(?:under|below|less than)\s+\$?\d[\d,]*(?:\.\d+)?"#, options: .regularExpression) {
            return String(text[range])
        }
        if let range = lower.range(of: #"(?:above|over)\s+\$?\d[\d,]*(?:\.\d+)?"#, options: .regularExpression) {
            return String(text[range])
        }
        return nil
    }

    public static func deriveTitle(from prompt: String) -> String {
        let cleaned = prompt
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\n", with: " ")
        let words = cleaned.split(whereSeparator: \.isWhitespace).prefix(5).map(String.init)
        let joined = words.joined(separator: " ")
        guard !joined.isEmpty else { return "Routine" }
        let capped = joined.count > 36 ? String(joined.prefix(35)) + "…" : joined
        return capped.prefix(1).uppercased() + capped.dropFirst()
    }
}
