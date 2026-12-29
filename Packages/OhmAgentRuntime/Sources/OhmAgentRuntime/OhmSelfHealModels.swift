import Foundation
import OhmCore

/// Curated, typed catalog of repairs Ohm Ask may propose after `ohm_diagnose`.
/// Every action is scoped, validated, and requires explicit user confirmation.
public enum OhmRepairActionKind: String, Sendable, Codable, CaseIterable, Hashable {
    case siteUnblock = "site_unblock"
    case siteReblock = "site_reblock"
    case siteUnhideElements = "site_unhide_elements"
    case siteSwitchEngine = "site_switch_engine"
    case siteRememberEngine = "site_remember_engine"
    case siteForgetEngine = "site_forget_engine"
    case siteReloadAndRetest = "site_reload_and_retest"
    case siteClearCache = "site_clear_cache"
    case siteResetPermission = "site_reset_permission"
    case adblockRefreshLists = "adblock_refresh_lists"
    case settingUpdate = "setting_update"
    case settingReset = "setting_reset"
    case extensionDisable = "extension_disable"
    case extensionEnable = "extension_enable"
    case syncRetry = "sync_retry"
    case cliRepairSymlink = "cli_repair_symlink"
    case cliUpdateSkills = "cli_update_skills"
    case bugReportDraft = "bug_report_draft"

    /// Whether this action is an experiment/workaround that should trigger a
    /// bug-report suggestion if applied repeatedly on the same host.
    public var isWorkaround: Bool {
        switch self {
        case .siteUnblock, .siteSwitchEngine, .siteRememberEngine, .extensionDisable:
            true
        default:
            false
        }
    }
}

/// Request sent to the browser bridge for `ohm_diagnose`.
public struct AgentDiagnoseRequest: Sendable, Codable, Equatable {
    public let scope: String
    public let tabID: UUID?
    public let testURL: String?
    public let initiator: String?
    public let resourceType: String?
    public let settingQuery: String?
    public let symptom: String?
    public let reloadToCapture: Bool

    public init(
        scope: String = "all",
        tabID: UUID? = nil,
        testURL: String? = nil,
        initiator: String? = nil,
        resourceType: String? = nil,
        settingQuery: String? = nil,
        symptom: String? = nil,
        reloadToCapture: Bool = false
    ) {
        self.scope = scope
        self.tabID = tabID
        self.testURL = testURL
        self.initiator = initiator
        self.resourceType = resourceType
        self.settingQuery = settingQuery
        self.symptom = symptom
        self.reloadToCapture = reloadToCapture
    }
}

/// One typed finding emitted by `ohm_diagnose` and the native Check Ohm view.
public struct AgentDiagnosticFinding: Sendable, Codable, Identifiable, Hashable {
    public enum Severity: String, Sendable, Codable, Hashable {
        case healthy
        case info
        case warning
        case issue
    }

    public let id: String
    public let subsystem: String
    public let severity: Severity
    public let title: String
    public let detail: String
    public let evidence: [String]

    public init(
        id: String = UUID().uuidString,
        subsystem: String,
        severity: Severity,
        title: String,
        detail: String,
        evidence: [String] = []
    ) {
        self.id = id
        self.subsystem = subsystem
        self.severity = severity
        self.title = title
        self.detail = detail
        self.evidence = evidence
    }
}

/// Rule-level explanation of whether Ohm's ad blocker blocks a request.
public struct AgentAdBlockExplanation: Sendable, Codable, Equatable {
    public let url: String
    public let sourceURL: String
    public let resourceType: String
    public let isBlockingEnabled: Bool
    public let isSiteExempt: Bool
    public let shouldBlock: Bool
    public let verdict: String
    public let matchedFilter: String?
    public let exceptionFilter: String?
    public let matchedListName: String?
    public let isImportant: Bool
    public let isRedirect: Bool
    public let filterCompiling: Bool
    public let failingLists: [String]

    public init(
        url: String,
        sourceURL: String,
        resourceType: String,
        isBlockingEnabled: Bool,
        isSiteExempt: Bool,
        shouldBlock: Bool,
        verdict: String,
        matchedFilter: String? = nil,
        exceptionFilter: String? = nil,
        matchedListName: String? = nil,
        isImportant: Bool = false,
        isRedirect: Bool = false,
        filterCompiling: Bool = false,
        failingLists: [String] = []
    ) {
        self.url = url
        self.sourceURL = sourceURL
        self.resourceType = resourceType
        self.isBlockingEnabled = isBlockingEnabled
        self.isSiteExempt = isSiteExempt
        self.shouldBlock = shouldBlock
        self.verdict = verdict
        self.matchedFilter = matchedFilter
        self.exceptionFilter = exceptionFilter
        self.matchedListName = matchedListName
        self.isImportant = isImportant
        self.isRedirect = isRedirect
        self.filterCompiling = filterCompiling
        self.failingLists = failingLists
    }
}

/// Sanitized projection of one Ohm setting with its explicit agent safety tier.
public struct AgentSettingReading: Sendable, Codable, Identifiable, Hashable {
    public let id: String
    public let page: String
    public let title: String
    public let value: String
    public let isCustomized: Bool
    public let safetyTier: OhmSelfHealTier
    public let canReset: Bool
    public let note: String?

    public init(
        id: String,
        page: String,
        title: String,
        value: String,
        isCustomized: Bool = false,
        safetyTier: OhmSelfHealTier,
        canReset: Bool = false,
        note: String? = nil
    ) {
        self.id = id
        self.page = page
        self.title = title
        self.value = value
        self.isCustomized = isCustomized
        self.safetyTier = safetyTier
        self.canReset = canReset
        self.note = note
    }
}

/// Inline Settings or System Settings card for human-only actions that Ask never performs.
public struct AgentHumanActionCard: Sendable, Codable, Identifiable, Hashable {
    public let id: String
    public let title: String
    public let reason: String
    public let destination: String
    public let buttonLabel: String

    public init(
        id: String = UUID().uuidString,
        title: String,
        reason: String,
        destination: String,
        buttonLabel: String
    ) {
        self.id = id
        self.title = title
        self.reason = reason
        self.destination = destination
        self.buttonLabel = buttonLabel
    }
}

/// Single-use, time-bounded repair proposal issued by `ohm_diagnose` and bound to target state.
public struct AgentRepairProposal: Sendable, Codable, Identifiable, Hashable {
    public var id: String { proposalID }
    public let proposalID: String
    public let actionKind: OhmRepairActionKind
    public let tier: OhmSelfHealTier
    public let title: String
    public let summary: String
    public let scope: String
    public let host: String?
    public let tabID: UUID?
    public let spaceID: UUID?
    public let beforeValue: String
    public let afterValue: String
    public let isUndoable: Bool
    public let parameters: [String: String]
    public let expiresAt: Date
    public let settingsDestination: String?

    public init(
        proposalID: String = UUID().uuidString,
        actionKind: OhmRepairActionKind,
        tier: OhmSelfHealTier = .confirmable,
        title: String,
        summary: String,
        scope: String,
        host: String? = nil,
        tabID: UUID? = nil,
        spaceID: UUID? = nil,
        beforeValue: String,
        afterValue: String,
        isUndoable: Bool = true,
        parameters: [String: String] = [:],
        expiresAt: Date = Date().addingTimeInterval(600),
        settingsDestination: String? = nil
    ) {
        self.proposalID = proposalID
        self.actionKind = actionKind
        self.tier = tier
        self.title = title
        self.summary = summary
        self.scope = scope
        self.host = host
        self.tabID = tabID
        self.spaceID = spaceID
        self.beforeValue = beforeValue
        self.afterValue = afterValue
        self.isUndoable = isUndoable
        self.parameters = parameters
        self.expiresAt = expiresAt
        self.settingsDestination = settingsDestination
    }
}

/// Full typed response from `ohm_diagnose`.
public struct AgentDiagnoseReport: Sendable, Codable, Equatable {
    public let scope: String
    public let generatedAt: Date
    public let summary: String
    public let findings: [AgentDiagnosticFinding]
    public let adBlockExplanation: AgentAdBlockExplanation?
    public let settings: [AgentSettingReading]
    public let proposals: [AgentRepairProposal]
    public let humanCards: [AgentHumanActionCard]
    public let recentEvents: [OhmDiagnosticEvent]
    public let recentRepairs: [OhmRepairRecord]
    public let bugReport: OhmBugReportBuilder.Draft?
    public let repeatWorkaroundWarning: String?

    public init(
        scope: String,
        generatedAt: Date = Date(),
        summary: String,
        findings: [AgentDiagnosticFinding] = [],
        adBlockExplanation: AgentAdBlockExplanation? = nil,
        settings: [AgentSettingReading] = [],
        proposals: [AgentRepairProposal] = [],
        humanCards: [AgentHumanActionCard] = [],
        recentEvents: [OhmDiagnosticEvent] = [],
        recentRepairs: [OhmRepairRecord] = [],
        bugReport: OhmBugReportBuilder.Draft? = nil,
        repeatWorkaroundWarning: String? = nil
    ) {
        self.scope = scope
        self.generatedAt = generatedAt
        self.summary = summary
        self.findings = findings
        self.adBlockExplanation = adBlockExplanation
        self.settings = settings
        self.proposals = proposals
        self.humanCards = humanCards
        self.recentEvents = recentEvents
        self.recentRepairs = recentRepairs
        self.bugReport = bugReport
        self.repeatWorkaroundWarning = repeatWorkaroundWarning
    }
}

/// Result returned by `ohm_repair` after applying or undoing a confirmed repair.
public struct AgentRepairOutcome: Sendable, Codable, Equatable {
    public let ok: Bool
    public let actionKind: String
    public let summary: String
    public let scope: String
    public let beforeValue: String
    public let afterValue: String
    public let verified: Bool
    public let verificationDetail: String
    public let repairID: UUID?
    public let isUndoable: Bool
    public let undoPayloadJSON: String?
    public let repeatWorkaroundWarning: String?
    public let bugReport: OhmBugReportBuilder.Draft?

    public init(
        ok: Bool,
        actionKind: String,
        summary: String,
        scope: String,
        beforeValue: String,
        afterValue: String,
        verified: Bool,
        verificationDetail: String,
        repairID: UUID? = nil,
        isUndoable: Bool = true,
        undoPayloadJSON: String? = nil,
        repeatWorkaroundWarning: String? = nil,
        bugReport: OhmBugReportBuilder.Draft? = nil
    ) {
        self.ok = ok
        self.actionKind = actionKind
        self.summary = summary
        self.scope = scope
        self.beforeValue = beforeValue
        self.afterValue = afterValue
        self.verified = verified
        self.verificationDetail = verificationDetail
        self.repairID = repairID
        self.isUndoable = isUndoable
        self.undoPayloadJSON = undoPayloadJSON
        self.repeatWorkaroundWarning = repeatWorkaroundWarning
        self.bugReport = bugReport
    }
}
