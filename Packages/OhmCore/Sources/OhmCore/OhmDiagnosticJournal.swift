import Foundation
import Synchronization

/// One redacted event captured in Ohm's bounded in-process diagnostic journal.
/// Never stores Private Space activity, credentials, or URL query strings.
public struct OhmDiagnosticEvent: Sendable, Codable, Identifiable, Hashable {
    public enum Severity: String, Sendable, Codable, Hashable {
        case notice
        case warning
        case error
    }

    public let id: UUID
    public let timestamp: Date
    public let subsystem: String
    public let severity: Severity
    public let code: String
    public let message: String
    public let host: String?

    public init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        subsystem: String,
        severity: Severity,
        code: String = "",
        message: String,
        host: String? = nil
    ) {
        self.id = id
        self.timestamp = timestamp
        self.subsystem = subsystem
        self.severity = severity
        self.code = code
        self.message = message
        self.host = host
    }
}

/// One change Ohm applied through self-healing, with metadata to display in
/// "Changes Ohm made" and revert via Undo.
public struct OhmRepairRecord: Sendable, Codable, Identifiable, Hashable {
    public let id: UUID
    public let timestamp: Date
    public let actionKind: String
    public let summary: String
    public let scope: String
    public let host: String?
    public let beforeValue: String
    public let afterValue: String
    public let verified: Bool
    public let isUndoable: Bool
    public let undoPayloadJSON: String?
    public var undoneAt: Date?

    public init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        actionKind: String,
        summary: String,
        scope: String,
        host: String? = nil,
        beforeValue: String,
        afterValue: String,
        verified: Bool = true,
        isUndoable: Bool = true,
        undoPayloadJSON: String? = nil,
        undoneAt: Date? = nil
    ) {
        self.id = id
        self.timestamp = timestamp
        self.actionKind = actionKind
        self.summary = summary
        self.scope = scope
        self.host = host
        self.beforeValue = beforeValue
        self.afterValue = afterValue
        self.verified = verified
        self.isUndoable = isUndoable
        self.undoPayloadJSON = undoPayloadJSON
        self.undoneAt = undoneAt
    }
}

/// Thread-safe, bounded, privacy-filtered diagnostic journal and repair ledger
/// shared across Ohm's subsystems, native "Check Ohm" UI, and internal Ask.
public final class OhmDiagnosticJournal: Sendable {
    // MARK: - Types

    private struct State: Sendable {
        var events: [OhmDiagnosticEvent] = []
        var repairs: [OhmRepairRecord] = []
        var crashCountsByHost: [String: Int] = [:]
        var lastAskFailure: (category: String, summary: String, timestamp: Date)?
    }

    // MARK: - Static Variables

    public static let shared = OhmDiagnosticJournal()
    public static let maxEvents = 300
    public static let maxRepairs = 100

    // MARK: - Variables

    private let state = Mutex<State>(State())

    // MARK: - Initializers

    public init() {}

    // MARK: - Actions - Recording

    /// Records a redacted event. Events from Private Spaces are dropped at collection.
    public func record(
        subsystem: String,
        severity: OhmDiagnosticEvent.Severity,
        code: String = "",
        message: String,
        host: String? = nil,
        isPrivateSpace: Bool = false
    ) {
        guard !isPrivateSpace else { return }
        let scrubbedMessage = Self.sanitize(message)
        let scrubbedHost = host.flatMap(Self.sanitizeHost)
        let event = OhmDiagnosticEvent(
            subsystem: subsystem,
            severity: severity,
            code: code,
            message: scrubbedMessage,
            host: scrubbedHost
        )
        state.withLock { s in
            s.events.append(event)
            if s.events.count > Self.maxEvents {
                s.events.removeFirst(s.events.count - Self.maxEvents)
            }
        }
    }

    public func recordPageCrash(host: String?, engine: String, reason: String, isPrivateSpace: Bool = false) {
        guard !isPrivateSpace else { return }
        let cleanHost = host.flatMap(Self.sanitizeHost)
        if let cleanHost {
            state.withLock { $0.crashCountsByHost[cleanHost, default: 0] += 1 }
        }
        record(
            subsystem: "Pages",
            severity: .error,
            code: "page_crash",
            message: "Renderer crash (\(engine)): \(reason)",
            host: cleanHost,
            isPrivateSpace: false
        )
    }

    public func recordAskFailure(category: String, summary: String, isPrivateSpace: Bool = false) {
        guard !isPrivateSpace else { return }
        let clean = Self.sanitize(summary)
        state.withLock { $0.lastAskFailure = (category, clean, Date()) }
        record(subsystem: "Ask", severity: .error, code: category, message: clean, isPrivateSpace: false)
    }

    @discardableResult
    public func recordRepair(_ record: OhmRepairRecord) -> OhmRepairRecord {
        let clean = OhmRepairRecord(
            id: record.id,
            timestamp: record.timestamp,
            actionKind: record.actionKind,
            summary: Self.sanitize(record.summary),
            scope: record.scope,
            host: record.host.flatMap(Self.sanitizeHost),
            beforeValue: Self.sanitize(record.beforeValue),
            afterValue: Self.sanitize(record.afterValue),
            verified: record.verified,
            isUndoable: record.isUndoable,
            undoPayloadJSON: record.undoPayloadJSON,
            undoneAt: record.undoneAt
        )
        state.withLock { s in
            s.repairs.append(clean)
            if s.repairs.count > Self.maxRepairs {
                s.repairs.removeFirst(s.repairs.count - Self.maxRepairs)
            }
        }
        self.record(
            subsystem: "SelfHeal",
            severity: .notice,
            code: clean.actionKind,
            message: "\(clean.summary) (\(clean.beforeValue) -> \(clean.afterValue))",
            host: clean.host
        )
        return clean
    }

    public func markRepairUndone(id: UUID) {
        state.withLock { s in
            if let index = s.repairs.firstIndex(where: { $0.id == id }) {
                s.repairs[index].undoneAt = Date()
            }
        }
        record(
            subsystem: "SelfHeal", severity: .notice, code: "repair_undone", message: "Reverted repair \(id.uuidString)"
        )
    }

    // MARK: - Actions - Querying

    public func recentEvents(subsystem: String? = nil, limit: Int = 50) -> [OhmDiagnosticEvent] {
        let clamped = max(1, min(limit, Self.maxEvents))
        return state.withLock { s in
            let filtered =
                subsystem == nil
                ? s.events
                : s.events.filter { $0.subsystem.caseInsensitiveCompare(subsystem!) == .orderedSame }
            return Array(filtered.suffix(clamped))
        }
    }

    public func recentRepairs(limit: Int = 30) -> [OhmRepairRecord] {
        let clamped = max(1, min(limit, Self.maxRepairs))
        return state.withLock { Array($0.repairs.suffix(clamped).reversed()) }
    }

    public func repair(id: UUID) -> OhmRepairRecord? {
        state.withLock { $0.repairs.first(where: { $0.id == id }) }
    }

    public func crashCount(forHost host: String) -> Int {
        guard let clean = Self.sanitizeHost(host) else { return 0 }
        return state.withLock { $0.crashCountsByHost[clean] ?? 0 }
    }

    public func allCrashCounts() -> [String: Int] {
        state.withLock { $0.crashCountsByHost }
    }

    public func lastAskFailure() -> (category: String, summary: String, timestamp: Date)? {
        state.withLock { $0.lastAskFailure }
    }

    /// Counts how many active (non-undone) workaround repairs of `actionKind` were applied
    /// for `host`, so repeated workarounds can be surfaced as likely product bugs.
    public func repeatedWorkaroundCount(forHost host: String, actionKind: String) -> Int {
        guard let clean = Self.sanitizeHost(host) else { return 0 }
        return state.withLock { s in
            s.repairs.filter { $0.host == clean && $0.actionKind == actionKind && $0.undoneAt == nil }.count
        }
    }

    public func reset() {
        state.withLock { $0 = State() }
    }

    // MARK: - Actions - Sanitization

    /// Scrubs secrets and strips query strings/fragments from embedded URLs so
    /// diagnostic logs and bug reports never leak tokens or session parameters.
    public static func sanitize(_ raw: String) -> String {
        let redacted = SecretRedactor.redact(raw)
        let pattern = #"https?://[^\s"'<>]+"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else {
            return String(redacted.prefix(500))
        }
        let ns = redacted as NSString
        var output = redacted
        let matches = regex.matches(in: redacted, range: NSRange(location: 0, length: ns.length))
        for match in matches.reversed() {
            let token = ns.substring(with: match.range)
            guard var comps = URLComponents(string: token) else { continue }
            comps.query = nil
            comps.fragment = nil
            comps.user = nil
            comps.password = nil
            if let safeURL = comps.string, let swiftRange = Range(match.range, in: output) {
                output.replaceSubrange(swiftRange, with: safeURL)
            }
        }
        return String(output.prefix(500))
    }

    public static func sanitizeHost(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty else { return nil }
        if let url = URL(string: trimmed), let host = url.host, !host.isEmpty {
            return host.lowercased()
        }
        let stripped = trimmed.split(separator: "/").first.map(String.init) ?? trimmed
        return stripped.isEmpty ? nil : stripped
    }
}

/// Formats a local, secret-scrubbed bug report and GitHub issue URL from
/// Ohm's diagnostic snapshot, recent journal events, and attempted repairs.
public enum OhmBugReportBuilder {
    public struct Input: Sendable {
        public let title: String
        public let symptom: String
        public let appVersion: String
        public let osVersion: String
        public let activeHost: String?
        public let activeEngine: String?
        public let adBlockSummary: String?
        public let syncSummary: String?
        public let harnessSummary: String?
        public let recentEvents: [OhmDiagnosticEvent]
        public let attemptedRepairs: [OhmRepairRecord]

        public init(
            title: String,
            symptom: String,
            appVersion: String,
            osVersion: String,
            activeHost: String? = nil,
            activeEngine: String? = nil,
            adBlockSummary: String? = nil,
            syncSummary: String? = nil,
            harnessSummary: String? = nil,
            recentEvents: [OhmDiagnosticEvent] = [],
            attemptedRepairs: [OhmRepairRecord] = []
        ) {
            self.title = title
            self.symptom = symptom
            self.appVersion = appVersion
            self.osVersion = osVersion
            self.activeHost = activeHost
            self.activeEngine = activeEngine
            self.adBlockSummary = adBlockSummary
            self.syncSummary = syncSummary
            self.harnessSummary = harnessSummary
            self.recentEvents = recentEvents
            self.attemptedRepairs = attemptedRepairs
        }
    }

    public struct Draft: Sendable, Codable, Equatable {
        public let title: String
        public let markdown: String
        public let githubIssueURL: String

        public init(title: String, markdown: String, githubIssueURL: String) {
            self.title = title
            self.markdown = markdown
            self.githubIssueURL = githubIssueURL
        }
    }

    public static func build(_ input: Input) -> Draft {
        let cleanTitle = OhmDiagnosticJournal.sanitize(input.title)
        let cleanSymptom = OhmDiagnosticJournal.sanitize(input.symptom)
        var lines: [String] = [
            "## Summary",
            cleanSymptom,
            "",
            "## Environment",
            "- Ohm version: \(OhmDiagnosticJournal.sanitize(input.appVersion))",
            "- OS: \(OhmDiagnosticJournal.sanitize(input.osVersion))",
        ]
        if let host = input.activeHost.flatMap(OhmDiagnosticJournal.sanitizeHost) {
            lines.append("- Affected host: `\(host)`")
        }
        if let engine = input.activeEngine {
            lines.append("- Active engine: `\(OhmDiagnosticJournal.sanitize(engine))`")
        }
        if let adBlock = input.adBlockSummary {
            lines.append("- Ad blocker: \(OhmDiagnosticJournal.sanitize(adBlock))")
        }
        if let sync = input.syncSummary {
            lines.append("- Sync: \(OhmDiagnosticJournal.sanitize(sync))")
        }
        if let harness = input.harnessSummary {
            lines.append("- AI harnesses: \(OhmDiagnosticJournal.sanitize(harness))")
        }
        if !input.attemptedRepairs.isEmpty {
            lines.append("")
            lines.append("## Attempted repairs")
            for repair in input.attemptedRepairs.prefix(10) {
                let status = repair.undoneAt != nil ? "undone" : (repair.verified ? "applied" : "unverified")
                lines.append("- \(repair.summary) (`\(repair.beforeValue)` -> `\(repair.afterValue)`, \(status))")
            }
        }
        if !input.recentEvents.isEmpty {
            lines.append("")
            lines.append("## Recent redacted diagnostic timeline")
            let formatter = ISO8601DateFormatter()
            for event in input.recentEvents.suffix(15) {
                let hostSuffix = event.host.map { " [\($0)]" } ?? ""
                lines.append(
                    "- \(formatter.string(from: event.timestamp)) [\(event.subsystem)/\(event.severity.rawValue)]\(hostSuffix) \(event.message)"
                )
            }
        }
        let markdown = lines.joined(separator: "\n")
        var components = URLComponents(string: "https://github.com/0xCUB3/ohm/issues/new")!
        components.queryItems = [
            URLQueryItem(name: "title", value: cleanTitle),
            URLQueryItem(name: "body", value: String(markdown.prefix(4000))),
        ]
        return Draft(
            title: cleanTitle,
            markdown: markdown,
            githubIssueURL: components.string ?? "https://github.com/0xCUB3/ohm/issues/new"
        )
    }
}
