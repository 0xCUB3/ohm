import Foundation

// MARK: - Living Routines Core Models (Two-Tier, Zero State-0 Footprint)

public enum RoutineSchedule: Codable, Sendable, Hashable {
    case manual
    case onBrowserOpen
    case hourly
    case daily(hour: Int, minute: Int)
    case weekdays(hour: Int, minute: Int)
    case whenPageChanges(intervalMinutes: Int, condition: String?)
    /// Standard 5-field cron (`minute hour day-of-month month day-of-week`), e.g. `0 17 * * *`.
    case cron(String)
    /// Exact-time one-shot (e.g. an 8:00 AM registration). Fires once, then disables itself.
    case once(fireAt: Date)

    public var isScheduled: Bool {
        switch self {
        case .manual, .onBrowserOpen: return false
        case .hourly, .daily, .weekdays, .whenPageChanges, .cron, .once: return true
        }
    }

    public var isOneShot: Bool {
        if case .once = self { return true }
        return false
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
        case .cron(let expression):
            return "Cron · \(expression)"
        case .once(let fireAt):
            return "Once · \(fireAt.formatted(date: .abbreviated, time: .shortened))"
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
        case .cron: return "Cron"
        case .once(let fireAt): return fireAt.formatted(date: .omitted, time: .shortened)
        }
    }

    /// Computes the next deterministic wall-clock fire date after `reference`.
    /// Returns `nil` for manual / on-open schedules so zero timers are scheduled for them.
    /// A one-shot returns its `fireAt` (even if already past, so a missed fire still runs) until it has run once.
    public func nextFireDate(after reference: Date, lastRunAt: Date?, calendar: Calendar = .current) -> Date? {
        switch self {
        case .manual, .onBrowserOpen:
            return nil
        case .once(let fireAt):
            return lastRunAt == nil ? fireAt : nil
        case .cron(let expression):
            return CronExpression(expression)?.nextDate(after: reference, calendar: calendar)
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

    /// Reads a schedule as an agent or person writes it: a 5-field cron line, an ISO 8601 time for a one-shot,
    /// or a phrase such as `every weekday at 8:00`, `daily at 5pm` or `hourly`; nil when none fits.
    public init?(phrase: String) {
        let text = phrase.trimmingCharacters(in: .whitespacesAndNewlines)
        if CronExpression(text) != nil {
            self = .cron(text)
        } else if let date = try? Date(text, strategy: .iso8601) {
            self = .once(fireAt: date)
        } else if let detected = RoutinePromptParser.detect(in: "\(text) run")?.schedule {
            self = detected
        } else {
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
    /// Tools the prompt depends on; checked against the unattended tool set before every scheduled run.
    public var requiredTools: [String]
    /// Extra attempts after a failed run (time-critical one-shots retry quickly before alerting).
    public var maxRetries: Int
    /// Base backoff between retries; doubles per attempt, capped at 60 s.
    public var retryBackoffSeconds: Double
    /// Persisted next wall-clock fire time maintained by `OhmRoutineScheduler` (nil = not scheduled).
    public var nextFireAt: Date?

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
        lastContentHash: String? = nil,
        requiredTools: [String] = [],
        maxRetries: Int = 2,
        retryBackoffSeconds: Double = 2,
        nextFireAt: Date? = nil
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
        self.requiredTools = requiredTools
        self.maxRetries = max(0, maxRetries)
        self.retryBackoffSeconds = max(0, retryBackoffSeconds)
        self.nextFireAt = nextFireAt
    }

    /// Tolerates routines saved before the scheduling fields existed.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        title = try c.decode(String.self, forKey: .title)
        prompt = try c.decode(String.self, forKey: .prompt)
        spaceID = try c.decode(UUID.self, forKey: .spaceID)
        threadID = try c.decode(UUID.self, forKey: .threadID)
        targetURLs = try c.decode([String].self, forKey: .targetURLs)
        schedule = try c.decode(RoutineSchedule.self, forKey: .schedule)
        isEnabled = try c.decode(Bool.self, forKey: .isEnabled)
        trustCeiling = try c.decode(TrustDialMode.self, forKey: .trustCeiling)
        consecutiveFailures = try c.decode(Int.self, forKey: .consecutiveFailures)
        lastRunAt = try c.decodeIfPresent(Date.self, forKey: .lastRunAt)
        lastSummary = try c.decodeIfPresent(String.self, forKey: .lastSummary)
        lastStatus = try c.decode(RoutineRunStatus.self, forKey: .lastStatus)
        hasUnreadResult = try c.decode(Bool.self, forKey: .hasUnreadResult)
        recentRuns = try c.decode([RoutineRunRecord].self, forKey: .recentRuns)
        createdAt = try c.decode(Date.self, forKey: .createdAt)
        lastContentHash = try c.decodeIfPresent(String.self, forKey: .lastContentHash)
        requiredTools = try c.decodeIfPresent([String].self, forKey: .requiredTools) ?? []
        maxRetries = try c.decodeIfPresent(Int.self, forKey: .maxRetries) ?? 2
        retryBackoffSeconds = try c.decodeIfPresent(Double.self, forKey: .retryBackoffSeconds) ?? 2
        nextFireAt = try c.decodeIfPresent(Date.self, forKey: .nextFireAt)
    }

    /// Records one finished run through `RoutineGate` (3 consecutive failures auto-pause).
    /// Returns the final status, which is `.pausedAfterFailures` when this failure tripped the breaker.
    @discardableResult
    public mutating func recordOutcome(
        status: RoutineRunStatus,
        summary: String,
        changed: Bool,
        durationMs: Int,
        contentHash: String? = nil,
        now: Date = Date()
    ) -> RoutineRunStatus {
        var gate = RoutineGate()
        gate.configureRoutine(enabled: isEnabled, requiresChangeGate: schedule.requiresChangeGate)
        gate.consecutiveFailures = consecutiveFailures
        let succeeded = (status == .succeeded || status == .skippedNoChange)
        gate.finishRun(succeeded: succeeded)

        consecutiveFailures = gate.consecutiveFailures
        lastRunAt = now
        if let contentHash { lastContentHash = contentHash }
        let finalStatus: RoutineRunStatus = (!succeeded && !gate.routineEnabled) ? .pausedAfterFailures : status
        if finalStatus == .pausedAfterFailures { isEnabled = false }
        lastStatus = finalStatus
        lastSummary = summary
        if status == .succeeded { hasUnreadResult = true }
        recentRuns.insert(
            RoutineRunRecord(startedAt: now, status: finalStatus, summary: summary, changed: changed, durationMs: durationMs),
            at: 0
        )
        if recentRuns.count > Self.maxStoredRuns {
            recentRuns = Array(recentRuns.prefix(Self.maxStoredRuns))
        }
        return finalStatus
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

/// Standard 5-field cron expression: `minute hour day-of-month month day-of-week`.
/// Supports `*`, lists (`1,15`), ranges (`9-17`), steps (`*/15`, `0-30/10`), month/day names (`JAN`, `MON`),
/// and `7` as Sunday. When both day fields are restricted, a day matches either (Vixie cron semantics).
public struct CronExpression: Sendable, Hashable {
    public let minutes: Set<Int>
    public let hours: Set<Int>
    public let daysOfMonth: Set<Int>
    public let months: Set<Int>
    /// 0 = Sunday … 6 = Saturday.
    public let weekdays: Set<Int>
    private let dayOfMonthRestricted: Bool
    private let weekdayRestricted: Bool

    private static let monthNames = ["JAN", "FEB", "MAR", "APR", "MAY", "JUN", "JUL", "AUG", "SEP", "OCT", "NOV", "DEC"]
    private static let dayNames = ["SUN", "MON", "TUE", "WED", "THU", "FRI", "SAT"]

    public init?(_ expression: String) {
        let fields = expression.split(whereSeparator: \.isWhitespace).map { $0.uppercased() }
        guard fields.count == 5,
              let minutes = Self.parse(fields[0], 0...59, names: []),
              let hours = Self.parse(fields[1], 0...23, names: []),
              let dom = Self.parse(fields[2], 1...31, names: []),
              let months = Self.parse(fields[3], 1...12, names: Self.monthNames, nameBase: 1),
              let dow = Self.parse(fields[4], 0...7, names: Self.dayNames) else {
            return nil
        }
        self.minutes = minutes
        self.hours = hours
        self.daysOfMonth = dom
        self.months = months
        self.weekdays = Set(dow.map { $0 % 7 })
        self.dayOfMonthRestricted = fields[2] != "*"
        self.weekdayRestricted = fields[4] != "*"
    }

    private static func parse(_ field: String, _ bounds: ClosedRange<Int>, names: [String], nameBase: Int = 0) -> Set<Int>? {
        func value(_ token: Substring) -> Int? {
            if let n = Int(token) { return n }
            return names.firstIndex(of: String(token)).map { $0 + nameBase }
        }
        var result = Set<Int>()
        for part in field.split(separator: ",", omittingEmptySubsequences: false) {
            let pieces = part.split(separator: "/", omittingEmptySubsequences: false)
            guard pieces.count <= 2 else { return nil }
            var step = 1
            if pieces.count == 2 {
                guard let s = Int(pieces[1]), s > 0 else { return nil }
                step = s
            }
            let range: ClosedRange<Int>
            if pieces[0] == "*" {
                range = bounds
            } else if let dash = pieces[0].firstIndex(of: "-") {
                guard let lo = value(pieces[0][..<dash]),
                      let hi = value(pieces[0][pieces[0].index(after: dash)...]), lo <= hi else { return nil }
                range = lo...hi
            } else {
                guard let v = value(pieces[0]) else { return nil }
                range = v...(pieces.count == 2 ? bounds.upperBound : v)
            }
            guard bounds.contains(range.lowerBound), bounds.contains(range.upperBound) else { return nil }
            result.formUnion(stride(from: range.lowerBound, through: range.upperBound, by: step))
        }
        return result.isEmpty ? nil : result
    }

    private func dayMatches(day: Int, weekday: Int) -> Bool {
        let domHit = daysOfMonth.contains(day)
        let dowHit = weekdays.contains(weekday)
        if dayOfMonthRestricted && weekdayRestricted { return domHit || dowHit }
        return domHit && dowHit
    }

    /// First matching minute strictly after `reference`, searching up to 8 years (covers Feb 29); nil if none.
    public func nextDate(after reference: Date, calendar: Calendar = .current) -> Date? {
        let sortedHours = hours.sorted()
        let sortedMinutes = minutes.sorted()
        let referenceHour = calendar.component(.hour, from: reference)
        var day = calendar.startOfDay(for: reference)
        var isFirstDay = true
        for _ in 0..<(366 * 8) {
            let c = calendar.dateComponents([.year, .month, .day, .weekday], from: day)
            if let y = c.year, let mo = c.month, let d = c.day, let wd = c.weekday,
               months.contains(mo), dayMatches(day: d, weekday: wd - 1) {
                for h in sortedHours where !isFirstDay || h >= referenceHour {
                    for m in sortedMinutes {
                        let comps = DateComponents(year: y, month: mo, day: d, hour: h, minute: m)
                        if let date = calendar.date(from: comps), date > reference {
                            return date
                        }
                    }
                }
            }
            guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { return nil }
            day = next
            isFirstDay = false
        }
        return nil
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
