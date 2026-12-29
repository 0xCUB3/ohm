import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import OhmAgentRuntime
import OhmCore
import OhmMemory

/// Shared deterministic diagnostic and repair service for Ohm on macOS.
/// Feeds both the native non-AI "Check Ohm" health UI and internal Ask's
/// `ohm_diagnose` / `ohm_repair` tools from one source of truth.
@MainActor
final class OhmMacDiagnosticsService {
    // MARK: - Types

    private struct SettingDescriptor {
        let id: String
        let page: String
        let title: String
        let choice: AppPreferenceSwitch
        let read: (AppPreferences) -> Bool
        let defaultValue: Bool
    }

    private struct UndoPayload: Codable {
        let actionKind: String
        let tabID: UUID?
        let spaceID: UUID?
        let host: String?
        let originScheme: String?
        let originPort: Int?
        let previousBool: Bool?
        let previousEngine: String?
        let settingID: String?
        let extensionID: String?
    }

    // MARK: - Static Variables

    private static let safeSettings: [SettingDescriptor] = [
        SettingDescriptor(
            id: "offersTranslation", page: "General", title: "Offer Page Translation",
            choice: .offersTranslation, read: \.offersTranslation,
            defaultValue: AppPreferences.default.offersTranslation),
        SettingDescriptor(
            id: "automaticallyTranslates", page: "General", title: "Automatically Translate Pages",
            choice: .automaticallyTranslates, read: \.automaticallyTranslates,
            defaultValue: AppPreferences.default.automaticallyTranslates),
        SettingDescriptor(
            id: "checksSpelling", page: "General", title: "Check Spelling While Typing",
            choice: .checksSpelling, read: \.checksSpelling, defaultValue: AppPreferences.default.checksSpelling),
        SettingDescriptor(
            id: "automaticallyEntersPictureInPicture", page: "Media", title: "Auto Picture in Picture",
            choice: .automaticallyEntersPictureInPicture, read: \.automaticallyEntersPictureInPicture,
            defaultValue: AppPreferences.default.automaticallyEntersPictureInPicture),
        SettingDescriptor(
            id: "floatsVideoOnAppSwitch", page: "Media", title: "Float Video on App Switch",
            choice: .floatsVideoOnAppSwitch, read: \.floatsVideoOnAppSwitch,
            defaultValue: AppPreferences.default.floatsVideoOnAppSwitch),
        SettingDescriptor(
            id: "floatsVideoOnDesktopSwitch", page: "Media", title: "Float Video on Desktop Switch",
            choice: .floatsVideoOnDesktopSwitch, read: \.floatsVideoOnDesktopSwitch,
            defaultValue: AppPreferences.default.floatsVideoOnDesktopSwitch),
        SettingDescriptor(
            id: "floatsMutedVideo", page: "Media", title: "Float Muted Videos",
            choice: .floatsMutedVideo, read: \.floatsMutedVideo, defaultValue: AppPreferences.default.floatsMutedVideo),
        SettingDescriptor(
            id: "redocksVideoOnFocus", page: "Media", title: "Redock Video on Tab Focus",
            choice: .redocksVideoOnFocus, read: \.redocksVideoOnFocus,
            defaultValue: AppPreferences.default.redocksVideoOnFocus),
        SettingDescriptor(
            id: "automaticallyShowsDeveloperToolbar", page: "Advanced", title: "Show Developer Toolbar",
            choice: .automaticallyShowsDeveloperToolbar, read: \.automaticallyShowsDeveloperToolbar,
            defaultValue: AppPreferences.default.automaticallyShowsDeveloperToolbar),
        SettingDescriptor(
            id: "confirmsQuit", page: "General", title: "Confirm Before Quitting",
            choice: .confirmsQuit, read: \.confirmsQuit, defaultValue: AppPreferences.default.confirmsQuit),
        SettingDescriptor(
            id: "newTabsJoinFolder", page: "Tabs", title: "New Tabs Join Current Folder",
            choice: .newTabsJoinFolder, read: \.newTabsJoinFolder,
            defaultValue: AppPreferences.default.newTabsJoinFolder),
        SettingDescriptor(
            id: "unloadedSavedTabsStay", page: "Tabs", title: "Keep Unloaded Saved Tabs",
            choice: .unloadedSavedTabsStay, read: \.unloadedSavedTabsStay,
            defaultValue: AppPreferences.default.unloadedSavedTabsStay),
        SettingDescriptor(
            id: "savedTabFaviconReturnsToSavedURL", page: "Tabs", title: "Saved Tab Icon Returns Home",
            choice: .savedTabFaviconReturnsToSavedURL, read: \.savedTabFaviconReturnsToSavedURL,
            defaultValue: AppPreferences.default.savedTabFaviconReturnsToSavedURL),
        SettingDescriptor(
            id: "splitFocusFollowsMouse", page: "Tabs", title: "Split View Focus Follows Mouse",
            choice: .splitFocusFollowsMouse, read: \.splitFocusFollowsMouse,
            defaultValue: AppPreferences.default.splitFocusFollowsMouse),
        SettingDescriptor(
            id: "showsRecentTabs", page: "Command Palette", title: "Show Recent Tabs in Palette",
            choice: .showsRecentTabs, read: \.showsRecentTabs, defaultValue: AppPreferences.default.showsRecentTabs),
        SettingDescriptor(
            id: "searchesSitesWithTab", page: "Search", title: "Search Sites with Tab Key",
            choice: .searchesSitesWithTab, read: \.palette.searchesSitesWithTab,
            defaultValue: AppPreferences.default.palette.searchesSitesWithTab),
        SettingDescriptor(
            id: "showsPaletteTopHit", page: "Command Palette", title: "Show Palette Top Hit",
            choice: .showsPaletteTopHit, read: \.palette.showsTopHit,
            defaultValue: AppPreferences.default.palette.showsTopHit),
        SettingDescriptor(
            id: "prefersOpenTabs", page: "Command Palette", title: "Prefer Open Tabs in Palette",
            choice: .prefersOpenTabs, read: \.palette.prefersOpenTabs,
            defaultValue: AppPreferences.default.palette.prefersOpenTabs),
        SettingDescriptor(
            id: "showsPaletteReasons", page: "Command Palette", title: "Show Palette Match Reasons",
            choice: .showsPaletteReasons, read: \.palette.showsReasons,
            defaultValue: AppPreferences.default.palette.showsReasons),
        SettingDescriptor(
            id: "prefersSitesOverSearch", page: "Command Palette", title: "Prefer Sites Over Search",
            choice: .prefersSitesOverSearch, read: \.palette.prefersSitesOverSearch,
            defaultValue: AppPreferences.default.palette.prefersSitesOverSearch),
        SettingDescriptor(
            id: "completesInline", page: "Command Palette", title: "Inline URL Autocomplete",
            choice: .completesInline, read: \.palette.completesInline,
            defaultValue: AppPreferences.default.palette.completesInline),
        SettingDescriptor(
            id: "learnsPaletteChoices", page: "Command Palette", title: "Learn Palette Choices",
            choice: .learnsPaletteChoices, read: \.palette.learnsChoices,
            defaultValue: AppPreferences.default.palette.learnsChoices),
        SettingDescriptor(
            id: "showsNowPlaying", page: "Media", title: "Show Now Playing Controls",
            choice: .showsNowPlaying, read: { !$0.hidesNowPlaying },
            defaultValue: !AppPreferences.default.hidesNowPlaying),
    ]

    // MARK: - Variables

    private unowned let application: BrowserMacApplication

    private var browser: BrowserStore { application.browser }
    private var core: OhmKernel { browser.core }
    private var ohmToolPath: String { Bundle.main.bundleURL.appending(path: "Contents/Helpers/ohm").path }

    // MARK: - Initializers

    init(application: BrowserMacApplication) {
        self.application = application
    }

    // MARK: - Actions - Diagnosing

    func diagnose(_ request: AgentDiagnoseRequest, access: MemoryAccessContext? = nil) async throws
        -> AgentDiagnoseReport
    {
        if access?.isPrivateSpace == true {
            throw BrowserBridgeError.unsupportedAction("Ohm never inspects Private Spaces.")
        }
        let scope = request.scope.isEmpty ? "all" : request.scope
        let includeAll = scope == "all" || scope == "bug_report"

        var findings: [AgentDiagnosticFinding] = []
        var proposals: [AgentRepairProposal] = []
        var humanCards: [AgentHumanActionCard] = []
        var settings: [AgentSettingReading] = []
        var adBlockExplanation: AgentAdBlockExplanation?
        var activeHost: String?
        var activeEngineName: String?
        var repeatWarning: String?

        let target = resolveTargetTab(tabID: request.tabID)

        if includeAll || scope == "site" {
            let siteResult = await inspectSite(
                target: target,
                testURL: request.testURL,
                initiator: request.initiator,
                resourceType: request.resourceType,
                reloadToCapture: request.reloadToCapture
            )
            findings.append(contentsOf: siteResult.findings)
            proposals.append(contentsOf: siteResult.proposals)
            humanCards.append(contentsOf: siteResult.humanCards)
            if let explained = siteResult.explanation { adBlockExplanation = explained }
            activeHost = siteResult.host
            activeEngineName = siteResult.engineName
            repeatWarning = siteResult.repeatWarning
        }

        if includeAll || scope == "adblock" {
            let adResult = inspectAdBlocker(
                target: target,
                testURL: request.testURL,
                initiator: request.initiator,
                resourceType: request.resourceType
            )
            findings.append(contentsOf: adResult.findings)
            proposals.append(contentsOf: adResult.proposals)
            if adBlockExplanation == nil { adBlockExplanation = adResult.explanation }
        }

        if includeAll || scope == "settings" || request.settingQuery != nil {
            let settingResult = inspectSettings(query: request.settingQuery)
            findings.append(contentsOf: settingResult.findings)
            settings.append(contentsOf: settingResult.readings)
            proposals.append(contentsOf: settingResult.proposals)
            humanCards.append(contentsOf: settingResult.humanCards)
        }

        if includeAll || scope == "harnesses" {
            let harnessResult = await inspectHarnesses()
            findings.append(contentsOf: harnessResult.findings)
            proposals.append(contentsOf: harnessResult.proposals)
            humanCards.append(contentsOf: harnessResult.humanCards)
        }

        if includeAll || scope == "permissions" {
            let permResult = await inspectPermissions(spaceID: target?.space.id)
            findings.append(contentsOf: permResult.findings)
            humanCards.append(contentsOf: permResult.humanCards)
        }

        if includeAll || scope == "sync" {
            let syncResult = inspectSyncAndDevices()
            findings.append(contentsOf: syncResult.findings)
            proposals.append(contentsOf: syncResult.proposals)
            humanCards.append(contentsOf: syncResult.humanCards)
        }

        if includeAll || scope == "extensions" {
            let extResult = inspectExtensions(space: target?.space ?? unlockedSpaces().first)
            findings.append(contentsOf: extResult.findings)
            proposals.append(contentsOf: extResult.proposals)
        }

        let recentEvents = OhmDiagnosticJournal.shared.recentEvents(limit: scope == "logs" ? 60 : 25)
        let recentRepairs = OhmDiagnosticJournal.shared.recentRepairs(limit: 20)

        var bugDraft: OhmBugReportBuilder.Draft?
        if scope == "bug_report" || repeatWarning != nil {
            bugDraft = buildBugReportDraft(
                symptom: request.symptom ?? repeatWarning ?? "User-reported issue in Ohm",
                activeHost: activeHost,
                activeEngine: activeEngineName
            )
            if scope != "bug_report", bugDraft != nil {
                proposals.append(
                    AgentRepairProposal(
                        actionKind: .bugReportDraft,
                        tier: .confirmable,
                        title: "Draft Redacted Bug Report",
                        summary:
                            "Prepare a local, secret-scrubbed bug report and GitHub issue link without uploading anything.",
                        scope: "Local draft only",
                        host: activeHost,
                        beforeValue: "No report",
                        afterValue: "Local Markdown draft + GitHub link",
                        isUndoable: false,
                        parameters: ["symptom": request.symptom ?? repeatWarning ?? "Repeated workaround needed"]
                    ))
            }
        }

        let issueCount = findings.filter { $0.severity == .issue }.count
        let warningCount = findings.filter { $0.severity == .warning }.count
        let summary: String
        if issueCount > 0 {
            let issueWord = issueCount == 1 ? "issue" : "issues"
            let warnWord = warningCount == 1 ? "warning" : "warnings"
            summary =
                warningCount > 0
                ? "\(issueCount) \(issueWord) and \(warningCount) \(warnWord) found."
                : "\(issueCount) \(issueWord) found."
        } else if warningCount > 0 {
            let warnWord = warningCount == 1 ? "warning" : "warnings"
            summary = "\(warningCount) \(warnWord), no critical issues."
        } else {
            summary = "Everything checked looks healthy."
        }

        return AgentDiagnoseReport(
            scope: scope,
            summary: summary,
            findings: findings,
            adBlockExplanation: adBlockExplanation,
            settings: settings,
            proposals: proposals,
            humanCards: deduplicatedCards(humanCards),
            recentEvents: recentEvents,
            recentRepairs: recentRepairs,
            bugReport: bugDraft,
            repeatWorkaroundWarning: repeatWarning
        )
    }

    /// Generates a local, secret-scrubbed bug report ready for the person to review or copy.
    func buildBugReportDraft(
        symptom: String,
        activeHost: String? = nil,
        activeEngine: String? = nil
    ) -> OhmBugReportBuilder.Draft {
        let appVersion =
            (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev")
            + " (" + (Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "0") + ")"
        let osVersion = ProcessInfo.processInfo.operatingSystemVersionString
        let filterSummary: String? = (try? core.query(GetFilterLists())).map { lists in
            let failing = lists.lists.filter { $0.isOn && $0.health.isFailure }.map(\.list.name)
            return "on=\(lists.isOn), failing=\(failing.isEmpty ? "none" : failing.joined(separator: ","))"
        }
        let syncStatus = application.cloudSync.status
        let hasError = syncStatus.problem != nil || syncStatus.failureMessage != nil
        let syncSummary =
            "enabled=\(syncStatus.isEnabled), phase=\(String(localized: syncStatus.phase.title)), error=\(hasError), conflict=\(syncStatus.conflict != nil)"
        let titleHost = activeHost.map { " on \($0)" } ?? ""
        return OhmBugReportBuilder.build(
            OhmBugReportBuilder.Input(
                title: "Ohm issue\(titleHost)",
                symptom: symptom,
                appVersion: appVersion,
                osVersion: osVersion,
                activeHost: activeHost,
                activeEngine: activeEngine,
                adBlockSummary: filterSummary,
                syncSummary: syncSummary,
                recentEvents: OhmDiagnosticJournal.shared.recentEvents(limit: 20),
                attemptedRepairs: OhmDiagnosticJournal.shared.recentRepairs(limit: 10)
            ))
    }

    // MARK: - Actions - Repairing

    func applyRepair(_ proposal: AgentRepairProposal) async throws -> AgentRepairOutcome {
        switch proposal.actionKind {
        case .siteUnblock, .siteReblock:
            return try applySiteBlockingRepair(proposal, blocks: proposal.actionKind == .siteReblock)

        case .siteUnhideElements:
            return try applyUnhideElementsRepair(proposal)

        case .siteSwitchEngine:
            return try await applySwitchEngineRepair(proposal)

        case .siteRememberEngine:
            return try applyRememberEngineRepair(proposal)

        case .siteForgetEngine:
            return try applyForgetEngineRepair(proposal)

        case .siteReloadAndRetest:
            return try await applyReloadAndRetestRepair(proposal)

        case .siteClearCache:
            return try await applyClearSiteCacheRepair(proposal)

        case .siteResetPermission:
            return try applyResetSitePermissionRepair(proposal)

        case .adblockRefreshLists:
            return try applyRefreshFilterListsRepair(proposal)

        case .settingUpdate, .settingReset:
            return try applySafeSettingRepair(proposal)

        case .extensionDisable, .extensionEnable:
            return try applyExtensionRepair(proposal, enable: proposal.actionKind == .extensionEnable)

        case .syncRetry:
            await application.cloudSync.refresh()
            let syncStatus = application.cloudSync.status
            let hasError = syncStatus.problem != nil || syncStatus.failureMessage != nil
            return AgentRepairOutcome(
                ok: !hasError,
                actionKind: proposal.actionKind.rawValue,
                summary: proposal.title,
                scope: proposal.scope,
                beforeValue: proposal.beforeValue,
                afterValue: String(localized: syncStatus.phase.title),
                verified: !hasError,
                verificationDetail: hasError
                    ? "Sync still reports an error. Open Settings -> Health to review diagnostics."
                    : "Triggered iCloud sync; status is now \(String(localized: syncStatus.phase.title)).",
                isUndoable: false
            )

        case .cliRepairSymlink:
            let setup = ExternalAgentSetup()
            try setup.installCLISymlink(from: ohmToolPath)
            let status = setup.cliSymlinkStatus(expectedTarget: ohmToolPath)
            let verified = status == .linked
            return AgentRepairOutcome(
                ok: verified,
                actionKind: proposal.actionKind.rawValue,
                summary: proposal.title,
                scope: proposal.scope,
                beforeValue: proposal.beforeValue,
                afterValue: verified ? "Linked at ~/.local/bin/ohm" : "Not linked",
                verified: verified,
                verificationDetail: verified
                    ? "Verified ~/.local/bin/ohm points to this copy of Ohm."
                    : "Symlink could not be verified after installation.",
                isUndoable: false
            )

        case .cliUpdateSkills:
            let statuses = try await Task.detached(priority: .userInitiated) {
                try ExternalAgentSetup.installSkillsAuto()
            }.value
            let installed = statuses.filter { $0.state == .installed }.count
            return AgentRepairOutcome(
                ok: true,
                actionKind: proposal.actionKind.rawValue,
                summary: proposal.title,
                scope: proposal.scope,
                beforeValue: proposal.beforeValue,
                afterValue: "\(installed) agent target(s) updated",
                verified: true,
                verificationDetail: "Updated managed Ohm skills for \(installed) local coding agent(s).",
                isUndoable: false
            )

        case .bugReportDraft:
            let draft = buildBugReportDraft(
                symptom: proposal.parameters["symptom"] ?? proposal.summary,
                activeHost: proposal.host,
                activeEngine: proposal.parameters["engine"]
            )
            return AgentRepairOutcome(
                ok: true,
                actionKind: proposal.actionKind.rawValue,
                summary: proposal.title,
                scope: "Local draft only",
                beforeValue: "No report",
                afterValue: "Draft ready",
                verified: true,
                verificationDetail:
                    "Generated a redacted local bug report and prefilled GitHub issue URL. Nothing was uploaded.",
                isUndoable: false,
                bugReport: draft
            )
        }
    }

    func undoRepair(_ record: OhmRepairRecord) async throws -> AgentRepairOutcome {
        guard let payloadString = record.undoPayloadJSON,
            let data = payloadString.data(using: .utf8),
            let payload = try? JSONDecoder().decode(UndoPayload.self, from: data)
        else {
            throw BrowserBridgeError.unsupportedAction("This repair has no structured undo payload.")
        }

        switch payload.actionKind {
        case OhmRepairActionKind.siteUnblock.rawValue, OhmRepairActionKind.siteReblock.rawValue:
            guard let spaceID = payload.spaceID, let host = payload.host, let previousBlocks = payload.previousBool,
                let origin = makeOrigin(
                    scheme: payload.originScheme ?? "https", host: host, port: payload.originPort ?? 443)
            else {
                throw BrowserBridgeError.unsupportedAction("Missing site blocking undo target.")
            }
            _ = try core.send(SetSiteContentBlocking(spaceID: spaceID, origin: origin, blocks: previousBlocks))
            if let tabID = payload.tabID, let target = resolveTargetTab(tabID: tabID) {
                target.page?.performReload(.standard)
            }
            return AgentRepairOutcome(
                ok: true,
                actionKind: "undo",
                summary: "Reverted \(record.summary)",
                scope: record.scope,
                beforeValue: record.afterValue,
                afterValue: record.beforeValue,
                verified: true,
                verificationDetail: "Restored ad blocking for \(host) to \(previousBlocks ? "On" : "Off").",
                isUndoable: false
            )

        case OhmRepairActionKind.siteSwitchEngine.rawValue:
            guard let tabID = payload.tabID, let prev = payload.previousEngine,
                let target = resolveTargetTab(tabID: tabID)
            else {
                throw BrowserBridgeError.unsupportedAction("The tab is no longer open.")
            }
            let toKind: EngineKind = prev == "chromium" ? .chromium : .webKit
            _ = target.page?.corePage.move(to: toKind)
            return AgentRepairOutcome(
                ok: true,
                actionKind: "undo",
                summary: "Reverted \(record.summary)",
                scope: record.scope,
                beforeValue: record.afterValue,
                afterValue: record.beforeValue,
                verified: true,
                verificationDetail: "Switched tab back to \(prev).",
                isUndoable: false
            )

        case OhmRepairActionKind.siteRememberEngine.rawValue:
            guard let host = payload.host,
                let origin = makeOrigin(
                    scheme: payload.originScheme ?? "https", host: host, port: payload.originPort ?? 443)
            else {
                throw BrowserBridgeError.unsupportedAction("Missing site origin for engine rule undo.")
            }
            _ = try core.send(ForgetEngineRule(origin: origin))
            return AgentRepairOutcome(
                ok: true,
                actionKind: "undo",
                summary: "Reverted \(record.summary)",
                scope: record.scope,
                beforeValue: record.afterValue,
                afterValue: "Default engine",
                verified: true,
                verificationDetail: "Removed remembered engine rule for \(host).",
                isUndoable: false
            )

        case OhmRepairActionKind.siteForgetEngine.rawValue:
            guard let spaceID = payload.spaceID, let host = payload.host, let prev = payload.previousEngine,
                let origin = makeOrigin(
                    scheme: payload.originScheme ?? "https", host: host, port: payload.originPort ?? 443)
            else {
                throw BrowserBridgeError.unsupportedAction("Missing engine rule undo details.")
            }
            let kind: EngineKind = prev == "chromium" ? .chromium : .webKit
            _ = try core.send(ChooseSiteEngine(spaceID: spaceID, origin: origin, engine: kind))
            return AgentRepairOutcome(
                ok: true,
                actionKind: "undo",
                summary: "Reverted \(record.summary)",
                scope: record.scope,
                beforeValue: record.afterValue,
                afterValue: prev,
                verified: true,
                verificationDetail: "Restored remembered engine rule (\(prev)) for \(host).",
                isUndoable: false
            )

        case OhmRepairActionKind.settingUpdate.rawValue, OhmRepairActionKind.settingReset.rawValue:
            guard let settingID = payload.settingID, let prev = payload.previousBool,
                let descriptor = Self.safeSettings.first(where: { $0.id == settingID }),
                let workspaceID = primaryWorkspaceID()
            else {
                throw BrowserBridgeError.unsupportedAction("Missing setting undo details.")
            }
            _ = try core.send(SetAppPreferenceSwitch(workspaceID: workspaceID, choice: descriptor.choice, isOn: prev))
            return AgentRepairOutcome(
                ok: true,
                actionKind: "undo",
                summary: "Reverted \(descriptor.title)",
                scope: record.scope,
                beforeValue: record.afterValue,
                afterValue: prev ? "On" : "Off",
                verified: true,
                verificationDetail: "Restored '\(descriptor.title)' to \(prev ? "On" : "Off").",
                isUndoable: false
            )

        case OhmRepairActionKind.extensionDisable.rawValue, OhmRepairActionKind.extensionEnable.rawValue:
            guard let spaceID = payload.spaceID, let extensionID = payload.extensionID,
                let prevEnabled = payload.previousBool
            else {
                throw BrowserBridgeError.unsupportedAction("Missing extension undo details.")
            }
            _ = try core.send(
                ChangeExtension(
                    spaceID: spaceID, extensionID: extensionID,
                    change: prevEnabled ? .enable : .disable))
            return AgentRepairOutcome(
                ok: true,
                actionKind: "undo",
                summary: "Reverted \(record.summary)",
                scope: record.scope,
                beforeValue: record.afterValue,
                afterValue: prevEnabled ? "Enabled" : "Disabled",
                verified: true,
                verificationDetail: "Restored extension state to \(prevEnabled ? "Enabled" : "Disabled").",
                isUndoable: false
            )

        default:
            throw BrowserBridgeError.unsupportedAction("Undo is not supported for '\(payload.actionKind)'.")
        }
    }

    // MARK: - Actions - Subsystem Probes

    private struct ResolvedTarget {
        let space: SpaceModel
        let tab: TabStateModel
        let page: BrowserPage?
        let url: URL?
    }

    private func unlockedSpaces() -> [SpaceModel] {
        core.state.workspaces.values.filter(\.kind.keepsAppPreferences)
            .flatMap(\.spaces.models)
            .filter { !application.spaceAccess.isLocked($0) }
    }

    private func primaryWorkspaceID() -> UUID? {
        core.state.workspaces.values.first(where: \.kind.keepsAppPreferences)?.id
    }

    private func resolveTargetTab(tabID: UUID?) -> ResolvedTarget? {
        let spaces = unlockedSpaces()
        if let tabID {
            for space in spaces {
                if let tab = space.tabs.model(tabID), tab.nativeView == nil {
                    let page = application.pages.residentPage(ofTab: tab.id)
                    let url =
                        page?.live.displayURL ?? page?.live.url.flatMap(URL.init(string:))
                        ?? tab.url.flatMap(URL.init(string:))
                    return ResolvedTarget(space: space, tab: tab, page: page, url: url)
                }
            }
            return nil
        }
        guard let shown = browser.shownSpace, let space = spaces.first(where: { $0.id == shown.id }),
            let selectedID = browser.selectedTabID(in: space.id),
            let tab = space.tabs.model(selectedID), tab.nativeView == nil
        else { return nil }
        let page = application.pages.residentPage(ofTab: tab.id)
        let url =
            page?.live.displayURL ?? page?.live.url.flatMap(URL.init(string:)) ?? tab.url.flatMap(URL.init(string:))
        return ResolvedTarget(space: space, tab: tab, page: page, url: url)
    }

    private func inspectSite(
        target: ResolvedTarget?,
        testURL: String?,
        initiator: String?,
        resourceType: String?,
        reloadToCapture: Bool
    ) async -> (
        findings: [AgentDiagnosticFinding],
        proposals: [AgentRepairProposal],
        humanCards: [AgentHumanActionCard],
        explanation: AgentAdBlockExplanation?,
        host: String?,
        engineName: String?,
        repeatWarning: String?
    ) {
        guard let target else {
            return (
                [
                    AgentDiagnosticFinding(
                        subsystem: "Site", severity: .info, title: "No active web tab",
                        detail: "Open a non-private web tab to diagnose page loading, ad blocking, or engine issues.")
                ],
                [], [], nil, nil, nil, nil
            )
        }

        var findings: [AgentDiagnosticFinding] = []
        var proposals: [AgentRepairProposal] = []
        let humanCards: [AgentHumanActionCard] = []
        var explanation: AgentAdBlockExplanation?

        let urlString = target.url?.absoluteString ?? ""
        let host = target.url?.host?.lowercased()
        let origin = target.url.flatMap { makeOrigin(from: $0) }
        let currentEngine = target.page?.corePage.state?.engine ?? defaultEngine()
        let engineLabel = currentEngine == .chromium ? "Chromium (Compatibility)" : "WebKit"
        let hasChromium = core.state.engines?.engines.contains(where: { $0.kind == .chromium }) ?? false

        if reloadToCapture, let page = target.page {
            _ = page.enginePage.observeActivity(true)
            page.performReload(.standard)
            try? await Task.sleep(for: .seconds(2))
        }

        var evidence: [String] = ["Engine: \(engineLabel)"]
        if let host { evidence.append("Host: \(host)") }
        if let failure = target.page?.webContentFailureMessage, !failure.isEmpty {
            evidence.append("Load error: \(OhmDiagnosticJournal.sanitize(failure))")
            findings.append(
                AgentDiagnosticFinding(
                    subsystem: "Site", severity: .issue,
                    title: "Page failed to load on \(host ?? "current tab")",
                    detail: OhmDiagnosticJournal.sanitize(failure),
                    evidence: evidence))
        }

        if let host {
            let crashes = OhmDiagnosticJournal.shared.crashCount(forHost: host)
            if crashes > 0 {
                findings.append(
                    AgentDiagnosticFinding(
                        subsystem: "Site", severity: .warning,
                        title: "Repeated renderer crashes on \(host)",
                        detail: "This session recorded \(crashes) renderer crash(es) for \(host).",
                        evidence: ["Crash count: \(crashes)", "Current engine: \(engineLabel)"]))
            }
        }

        // Ad-block state and rule-level dry-run.
        let blockingGlobal = (try? core.query(ContentBlockingApplies(spaceID: target.space.id, origin: nil))) ?? false
        let blockingOnSite =
            (try? core.query(ContentBlockingApplies(spaceID: target.space.id, origin: origin))) ?? false
        evidence.append("Ad blocking: \(blockingOnSite ? "Active" : (blockingGlobal ? "Exempt for site" : "Off"))")

        let dryRunTarget = testURL ?? (urlString.isEmpty ? nil : urlString)
        if let dryRunTarget, let source = initiator ?? (urlString.isEmpty ? dryRunTarget : urlString) as String? {
            let kind = blockedRequestKind(named: resourceType ?? "document")
            if let explained = try? core.query(
                ExplainBlockedRequest(
                    spaceID: target.space.id, url: dryRunTarget, sourceURL: source, resourceKind: kind))
            {
                explanation = AgentAdBlockExplanation(
                    url: OhmDiagnosticJournal.sanitize(dryRunTarget),
                    sourceURL: OhmDiagnosticJournal.sanitize(source),
                    resourceType: kind.name,
                    isBlockingEnabled: explained.isBlockingEnabled,
                    isSiteExempt: explained.isSiteExempt,
                    shouldBlock: explained.shouldBlock,
                    verdict: explained.verdict,
                    matchedFilter: explained.matchedFilter,
                    exceptionFilter: explained.exceptionFilter,
                    matchedListName: explained.matchedListName,
                    isImportant: explained.isImportant,
                    isRedirect: explained.isRedirect,
                    filterCompiling: explained.filterCompiling,
                    failingLists: explained.failingLists
                )
                if explained.shouldBlock {
                    let ruleNote = explained.matchedFilter.map { "Rule `\($0)`" } ?? "Matching filter rule"
                    let listNote = explained.matchedListName.map { " in \($0)" } ?? ""
                    findings.append(
                        AgentDiagnosticFinding(
                            subsystem: "Ad Blocker", severity: .warning,
                            title: "Request blocked by Ohm Ad Blocker",
                            detail: "\(ruleNote)\(listNote) blocks \(OhmDiagnosticJournal.sanitize(dryRunTarget)).",
                            evidence: [
                                "Verdict: \(explained.verdict)",
                                "List: \(explained.matchedListName ?? "Unknown")",
                                "Filter: \(explained.matchedFilter ?? "Unknown")",
                            ]))
                }
            }
        }

        // Site permissions for this host.
        if let origin {
            let records = (core.state.sitePermissions[target.space.id] ?? []).filter { $0.origin == origin }
            for record in records {
                let decisionName = String(describing: record.decision)
                findings.append(
                    AgentDiagnosticFinding(
                        subsystem: "Site Permissions", severity: .info,
                        title: "\(record.permission.name) permission for \(origin.host)",
                        detail: "Current site decision: \(decisionName).",
                        evidence: ["Space: \(target.space.settings.name)", "Decision: \(decisionName)"]))
                proposals.append(
                    AgentRepairProposal(
                        actionKind: .siteResetPermission,
                        tier: .confirmable,
                        title: "Reset \(record.permission.name) Permission for \(origin.host)",
                        summary:
                            "Resets \(origin.host)'s saved \(record.permission.name) decision back to Ask (never grants silently).",
                        scope: "Space '\(target.space.settings.name)'",
                        host: origin.host,
                        tabID: target.tab.id,
                        spaceID: target.space.id,
                        beforeValue: decisionName,
                        afterValue: "Ask",
                        isUndoable: false,
                        parameters: ["recordID": record.id.uuidString]
                    ))
            }
        }

        // Propose scoped site repairs.
        if let host, let origin {
            if blockingOnSite {
                proposals.append(
                    AgentRepairProposal(
                        actionKind: .siteUnblock,
                        tier: .confirmable,
                        title: "Allow Ads & Trackers on \(host)",
                        summary:
                            "Adds a site exception for \(host) and reloads the tab so you can test if ad blocking caused the breakage.",
                        scope: "All Spaces for \(host)",
                        host: host,
                        tabID: target.tab.id,
                        spaceID: target.space.id,
                        beforeValue: "Blocking On",
                        afterValue: "Site Exempt",
                        isUndoable: true,
                        parameters: ["scheme": origin.scheme, "port": String(origin.port)]
                    ))
            } else if blockingGlobal {
                proposals.append(
                    AgentRepairProposal(
                        actionKind: .siteReblock,
                        tier: .confirmable,
                        title: "Re-enable Ad Blocker on \(host)",
                        summary: "Removes the site exception for \(host) and restores ad blocking.",
                        scope: "All Spaces for \(host)",
                        host: host,
                        tabID: target.tab.id,
                        spaceID: target.space.id,
                        beforeValue: "Site Exempt",
                        afterValue: "Blocking On",
                        isUndoable: true,
                        parameters: ["scheme": origin.scheme, "port": String(origin.port)]
                    ))
            }

            if !urlString.isEmpty {
                proposals.append(
                    AgentRepairProposal(
                        actionKind: .siteUnhideElements,
                        tier: .confirmable,
                        title: "Restore Hidden Elements on \(host)",
                        summary: "Clears custom element-picker hide rules saved for \(host).",
                        scope: "All Spaces for \(host)",
                        host: host,
                        tabID: target.tab.id,
                        spaceID: target.space.id,
                        beforeValue: "Custom hidden elements active",
                        afterValue: "Element hide rules cleared",
                        isUndoable: false,
                        parameters: ["pageURL": urlString]
                    ))
            }

            if hasChromium {
                let targetEngine = currentEngine == .chromium ? "webkit" : "chromium"
                let targetEngineTitle = targetEngine == "chromium" ? "Chromium (Compatibility)" : "WebKit"
                proposals.append(
                    AgentRepairProposal(
                        actionKind: .siteSwitchEngine,
                        tier: .confirmable,
                        title: "Try \(targetEngineTitle) on This Tab",
                        summary:
                            "Switches only this tab to \(targetEngineTitle) without changing your permanent site rules.",
                        scope: "This tab only",
                        host: host,
                        tabID: target.tab.id,
                        spaceID: target.space.id,
                        beforeValue: engineLabel,
                        afterValue: targetEngineTitle,
                        isUndoable: true,
                        parameters: ["engine": targetEngine]
                    ))

                let prefs = try? core.query(GetEnginePreferences())
                let hasRule = prefs?.rules.contains(where: { $0.origin == origin }) ?? false
                if !hasRule && currentEngine != defaultEngine() {
                    proposals.append(
                        AgentRepairProposal(
                            actionKind: .siteRememberEngine,
                            tier: .confirmable,
                            title: "Always Open \(host) in \(engineLabel)",
                            summary: "Saves a site rule so \(host) always uses \(engineLabel).",
                            scope: "Site rule for \(host)",
                            host: host,
                            tabID: target.tab.id,
                            spaceID: target.space.id,
                            beforeValue: "Default engine",
                            afterValue: engineLabel,
                            isUndoable: true,
                            parameters: [
                                "engine": currentEngine == .chromium ? "chromium" : "webkit",
                                "scheme": origin.scheme,
                                "port": String(origin.port),
                            ]
                        ))
                } else if hasRule {
                    proposals.append(
                        AgentRepairProposal(
                            actionKind: .siteForgetEngine,
                            tier: .confirmable,
                            title: "Reset Engine Rule for \(host)",
                            summary:
                                "Forgets the saved engine override for \(host) and returns to your default engine.",
                            scope: "Site rule for \(host)",
                            host: host,
                            tabID: target.tab.id,
                            spaceID: target.space.id,
                            beforeValue: engineLabel,
                            afterValue: "Default engine",
                            isUndoable: true,
                            parameters: [
                                "engine": currentEngine == .chromium ? "chromium" : "webkit",
                                "scheme": origin.scheme,
                                "port": String(origin.port),
                            ]
                        ))
                }
            }

            proposals.append(
                AgentRepairProposal(
                    actionKind: .siteClearCache,
                    tier: .confirmable,
                    title: "Clear Cache for \(host)",
                    summary: "Clears cached files for \(host) without touching cookies or signing you out.",
                    scope: "Cache only for \(host)",
                    host: host,
                    tabID: target.tab.id,
                    spaceID: target.space.id,
                    beforeValue: "Cached assets present",
                    afterValue: "Cache cleared (cookies kept)",
                    isUndoable: false
                ))

            proposals.append(
                AgentRepairProposal(
                    actionKind: .siteReloadAndRetest,
                    tier: .confirmable,
                    title: "Reload and Recheck \(host)",
                    summary:
                        "Reloads this tab with fresh console/network capture to confirm whether the page loads cleanly.",
                    scope: "This tab only",
                    host: host,
                    tabID: target.tab.id,
                    spaceID: target.space.id,
                    beforeValue: "Unverified",
                    afterValue: "Reloaded & checked",
                    isUndoable: false
                ))
        }

        if findings.isEmpty {
            findings.append(
                AgentDiagnosticFinding(
                    subsystem: "Site", severity: .healthy,
                    title: "Active tab ready (\(host ?? "page"))",
                    detail: "Running in \(engineLabel); ad blocking is \(blockingOnSite ? "active" : "off/exempt").",
                    evidence: evidence))
        }

        var repeatWarning: String?
        if let host {
            let engineSwitches = OhmDiagnosticJournal.shared.repeatedWorkaroundCount(
                forHost: host, actionKind: OhmRepairActionKind.siteSwitchEngine.rawValue)
            let unblocks = OhmDiagnosticJournal.shared.repeatedWorkaroundCount(
                forHost: host, actionKind: OhmRepairActionKind.siteUnblock.rawValue)
            if engineSwitches >= 2 || unblocks >= 2 {
                repeatWarning =
                    "Ohm has needed repeated workarounds on \(host) (\(engineSwitches) engine switch(es), \(unblocks) ad-block exception(s)). This may be an Ohm or engine bug worth reporting."
            }
        }

        return (findings, proposals, humanCards, explanation, host, engineLabel, repeatWarning)
    }

    private func inspectAdBlocker(
        target: ResolvedTarget?,
        testURL: String?,
        initiator: String?,
        resourceType: String?
    ) -> (
        findings: [AgentDiagnosticFinding],
        proposals: [AgentRepairProposal],
        explanation: AgentAdBlockExplanation?
    ) {
        var findings: [AgentDiagnosticFinding] = []
        var proposals: [AgentRepairProposal] = []
        var explanation: AgentAdBlockExplanation?

        if let lists = try? core.query(GetFilterLists()) {
            let enabledCatalog = lists.lists.filter(\.isOn)
            let failingCatalog = enabledCatalog.filter(\.health.isFailure).map(\.list.name)
            let failingCustom = lists.customLists.filter { $0.list.isOn && $0.health.isFailure }.map(\.title)
            let allFailing = failingCatalog + failingCustom
            let exceptions = (try? core.query(GetSiteContentBlocking())) ?? []

            if !allFailing.isEmpty {
                findings.append(
                    AgentDiagnosticFinding(
                        subsystem: "Ad Blocker", severity: .warning,
                        title: "\(allFailing.count) filter list(s) failed to update",
                        detail: "Ohm is still using the previous copy for: \(allFailing.joined(separator: ", ")).",
                        evidence: ["Enabled: \(lists.isOn)", "Site exceptions: \(exceptions.count)"]))
                proposals.append(
                    AgentRepairProposal(
                        actionKind: .adblockRefreshLists,
                        tier: .confirmable,
                        title: "Refresh Ad-Block Filter Lists",
                        summary: "Fetches fresh copies of enabled filter lists and recompiles content rules.",
                        scope: "All Spaces",
                        beforeValue: "\(allFailing.count) list(s) failing",
                        afterValue: "Refresh requested",
                        isUndoable: false
                    ))
            } else {
                findings.append(
                    AgentDiagnosticFinding(
                        subsystem: "Ad Blocker", severity: lists.isOn ? .healthy : .info,
                        title: lists.isOn ? "Ad blocker active" : "Ad blocker is off",
                        detail:
                            "\(enabledCatalog.count) built-in \(enabledCatalog.count == 1 ? "list" : "lists"), \(lists.customLists.filter(\.list.isOn).count) custom, \(exceptions.count) site \(exceptions.count == 1 ? "exception" : "exceptions").",
                        evidence: ["Enabled: \(lists.isOn)", "Customized: \(lists.isCustomized)"]))
            }
        }

        if let testURL, let space = target?.space ?? unlockedSpaces().first {
            let source = initiator ?? target?.url?.absoluteString ?? testURL
            let kind = blockedRequestKind(named: resourceType ?? "document")
            if let explained = try? core.query(
                ExplainBlockedRequest(spaceID: space.id, url: testURL, sourceURL: source, resourceKind: kind))
            {
                explanation = AgentAdBlockExplanation(
                    url: OhmDiagnosticJournal.sanitize(testURL),
                    sourceURL: OhmDiagnosticJournal.sanitize(source),
                    resourceType: kind.name,
                    isBlockingEnabled: explained.isBlockingEnabled,
                    isSiteExempt: explained.isSiteExempt,
                    shouldBlock: explained.shouldBlock,
                    verdict: explained.verdict,
                    matchedFilter: explained.matchedFilter,
                    exceptionFilter: explained.exceptionFilter,
                    matchedListName: explained.matchedListName,
                    isImportant: explained.isImportant,
                    isRedirect: explained.isRedirect,
                    filterCompiling: explained.filterCompiling,
                    failingLists: explained.failingLists
                )
            }
        }

        return (findings, proposals, explanation)
    }

    private func inspectSettings(query: String?) -> (
        findings: [AgentDiagnosticFinding],
        readings: [AgentSettingReading],
        proposals: [AgentRepairProposal],
        humanCards: [AgentHumanActionCard]
    ) {
        let prefs = core.state.workspaces.values.first(where: \.kind.keepsAppPreferences)?.appPreferences ?? .default
        let trimmed = query?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var readings: [AgentSettingReading] = []
        var proposals: [AgentRepairProposal] = []
        var humanCards: [AgentHumanActionCard] = []

        for descriptor in Self.safeSettings {
            let current = descriptor.read(prefs)
            let isCustomized = current != descriptor.defaultValue
            let matches =
                trimmed == nil || trimmed!.isEmpty
                || descriptor.title.lowercased().contains(trimmed!)
                || descriptor.id.lowercased().contains(trimmed!)
                || descriptor.page.lowercased().contains(trimmed!)
            guard matches else { continue }
            readings.append(
                AgentSettingReading(
                    id: descriptor.id,
                    page: descriptor.page,
                    title: descriptor.title,
                    value: current ? "On" : "Off",
                    isCustomized: isCustomized,
                    safetyTier: .confirmable,
                    canReset: isCustomized,
                    note: isCustomized ? "Changed from default (\(descriptor.defaultValue ? "On" : "Off"))" : nil
                ))
            if trimmed != nil && !trimmed!.isEmpty {
                proposals.append(
                    AgentRepairProposal(
                        actionKind: .settingUpdate,
                        tier: .confirmable,
                        title: "\(current ? "Turn Off" : "Turn On") \(descriptor.title)",
                        summary: "Updates '\(descriptor.title)' in Ohm Settings.",
                        scope: "All Spaces",
                        beforeValue: current ? "On" : "Off",
                        afterValue: current ? "Off" : "On",
                        isUndoable: true,
                        parameters: ["settingID": descriptor.id, "value": current ? "false" : "true"]
                    ))
                if isCustomized {
                    proposals.append(
                        AgentRepairProposal(
                            actionKind: .settingReset,
                            tier: .confirmable,
                            title: "Reset \(descriptor.title) to Default",
                            summary: "Restores '\(descriptor.title)' back to its shipping default.",
                            scope: "All Spaces",
                            beforeValue: current ? "On" : "Off",
                            afterValue: descriptor.defaultValue ? "On" : "Off",
                            isUndoable: true,
                            parameters: ["settingID": descriptor.id]
                        ))
                }
            }
        }

        // Security / human-only settings are always visible as read-only + Settings card.
        let trust = OhmAskTrust.saved
        let humanOnlyEntries: [(id: String, page: String, title: String, value: String, dest: String)] = [
            ("trustDial", "AI & Memory", "Ask Trust Level", trust.dial.rawValue, "aiAndMemory"),
            (
                "computerUse", "AI & Memory", "Computer Use (Mac Apps)", OhmMacComputer.isEnabled ? "On" : "Off",
                "aiAndMemory"
            ),
            (
                "defaultEngine", "General", "Default Engine", defaultEngine() == .chromium ? "Chromium" : "WebKit",
                "general"
            ),
        ]
        for entry in humanOnlyEntries {
            let matches =
                trimmed == nil || trimmed!.isEmpty
                || entry.title.lowercased().contains(trimmed!)
                || entry.id.lowercased().contains(trimmed!)
                || entry.page.lowercased().contains(trimmed!)
            guard matches else { continue }
            readings.append(
                AgentSettingReading(
                    id: entry.id,
                    page: entry.page,
                    title: entry.title,
                    value: entry.value,
                    isCustomized: false,
                    safetyTier: .humanOnly,
                    canReset: false,
                    note: "Must be changed directly in Settings"
                ))
            if trimmed != nil && !trimmed!.isEmpty {
                humanCards.append(
                    AgentHumanActionCard(
                        title: "Open \(entry.page) Settings",
                        reason: "\(entry.title) affects security or defaults and can only be changed directly by you.",
                        destination: entry.dest,
                        buttonLabel: "Open \(entry.page)"
                    ))
            }
        }

        let customizedCount = Self.safeSettings.filter { $0.read(prefs) != $0.defaultValue }.count
        let findings = [
            AgentDiagnosticFinding(
                subsystem: "Settings",
                severity: .info,
                title: "\(customizedCount) customized \(customizedCount == 1 ? "preference" : "preferences")",
                detail:
                    "\(readings.count) \(readings.count == 1 ? "setting" : "settings") inspected. Security and permission settings stay read-only to Ask."
            )
        ]
        return (findings, readings, proposals, humanCards)
    }

    private func inspectHarnesses() async -> (
        findings: [AgentDiagnosticFinding],
        proposals: [AgentRepairProposal],
        humanCards: [AgentHumanActionCard]
    ) {
        let tool = ohmToolPath
        let (report, symlinkStatus, skills) = await Task.detached(priority: .userInitiated) {
            let scanned = HarnessDiscovery.scan(checkAuth: true)
            let setup = ExternalAgentSetup()
            let link = setup.cliSymlinkStatus(expectedTarget: tool)
            let skillStatuses = ExternalAgentSetup.skillsStatus()
            return (scanned, link, skillStatuses)
        }.value

        var findings: [AgentDiagnosticFinding] = []
        var proposals: [AgentRepairProposal] = []
        var humanCards: [AgentHumanActionCard] = []

        let ready = report.harnesses.filter { $0.authStatus == .authenticated || $0.authStatus == .unknown }
        let unauthed = report.harnesses.filter { $0.authStatus == .unauthenticated }

        if ready.isEmpty {
            findings.append(
                AgentDiagnosticFinding(
                    subsystem: "AI & Harnesses", severity: .issue,
                    title: report.harnesses.isEmpty ? "No AI coding harnesses found" : "AI harnesses need sign-in",
                    detail: report.harnesses.isEmpty
                        ? "Install Claude Code or Codex so Ask can run on this Mac."
                        : "Found \(unauthed.map(\.displayName).joined(separator: ", ")), but none are signed in.",
                    evidence: report.harnesses.map { "\($0.displayName): \($0.authStatus.rawValue)" }))
            humanCards.append(
                AgentHumanActionCard(
                    title: "Configure AI Providers",
                    reason: "Sign in to Claude Code or Codex in Terminal, then re-check Ask readiness.",
                    destination: "aiAndMemory",
                    buttonLabel: "Open AI & Memory"
                ))
        } else {
            findings.append(
                AgentDiagnosticFinding(
                    subsystem: "AI & Harnesses", severity: .healthy,
                    title: "\(ready.count) AI \(ready.count == 1 ? "harness" : "harnesses") ready",
                    detail: "Ready: \(ready.map(\.displayName).joined(separator: ", "))."
                        + (unauthed.isEmpty
                            ? "" : " Needs sign-in: \(unauthed.map(\.displayName).joined(separator: ", "))."),
                    evidence: report.harnesses.map { "\($0.displayName): \($0.authStatus.rawValue)" }))
        }

        switch symlinkStatus {
        case .linked:
            findings.append(
                AgentDiagnosticFinding(
                    subsystem: "Command Line", severity: .healthy,
                    title: "ohm CLI linked",
                    detail: "~/.local/bin/ohm points to this copy of Ohm."))
        case .missing, .linkedElsewhere:
            let detail =
                if case .linkedElsewhere(let other) = symlinkStatus {
                    "~/.local/bin/ohm currently points to \(other)."
                } else {
                    "~/.local/bin/ohm is not installed."
                }
            findings.append(
                AgentDiagnosticFinding(
                    subsystem: "Command Line", severity: .warning,
                    title: "ohm CLI link needs update",
                    detail: detail))
            proposals.append(
                AgentRepairProposal(
                    actionKind: .cliRepairSymlink,
                    tier: .confirmable,
                    title: "Install / Repair ~/.local/bin/ohm Link",
                    summary:
                        "Links ~/.local/bin/ohm to this Ohm app bundle so Terminal and external agents can reach Ohm.",
                    scope: "This Mac",
                    beforeValue: symlinkStatus == .missing ? "Missing" : "Linked elsewhere",
                    afterValue: "Linked to current Ohm",
                    isUndoable: false
                ))
        case .foreign(let path):
            findings.append(
                AgentDiagnosticFinding(
                    subsystem: "Command Line", severity: .warning,
                    title: "~/.local/bin/ohm points to another tool",
                    detail: "Left untouched because it points to \(path)."))
        case .occupied:
            findings.append(
                AgentDiagnosticFinding(
                    subsystem: "Command Line", severity: .warning,
                    title: "~/.local/bin/ohm is occupied by another file",
                    detail: "Ohm did not overwrite an unrelated file at ~/.local/bin/ohm."))
        }

        let staleSkills = skills.filter { $0.state == .stale }
        if !staleSkills.isEmpty {
            findings.append(
                AgentDiagnosticFinding(
                    subsystem: "Command Line", severity: .warning,
                    title: "\(staleSkills.count) agent skill(s) out of date",
                    detail: "Update available for: \(staleSkills.map(\.agentName).joined(separator: ", "))."))
            proposals.append(
                AgentRepairProposal(
                    actionKind: .cliUpdateSkills,
                    tier: .confirmable,
                    title: "Update Managed Ohm Agent Skills",
                    summary:
                        "Refreshes Ohm's skill files for \(staleSkills.map(\.agentName).joined(separator: ", ")).",
                    scope: "This Mac",
                    beforeValue: "\(staleSkills.count) stale",
                    afterValue: "Up to date",
                    isUndoable: false
                ))
        }

        let cliEnabled = UserDefaults.standard.bool(forKey: OhmMacExternalAgentHost.enabledKey)
        if let failure = application.ohm.commandLineFailure {
            findings.append(
                AgentDiagnosticFinding(
                    subsystem: "Command Line", severity: .issue,
                    title: "Command line bridge error",
                    detail: OhmDiagnosticJournal.sanitize(failure)))
            humanCards.append(
                AgentHumanActionCard(
                    title: "Check Command Line Access",
                    reason: OhmDiagnosticJournal.sanitize(failure),
                    destination: "advanced",
                    buttonLabel: "Open Advanced"
                ))
        } else if cliEnabled {
            findings.append(
                AgentDiagnosticFinding(
                    subsystem: "Command Line", severity: .healthy,
                    title: "Command line access enabled",
                    detail: "External coding agents can connect to Ohm."))
        } else {
            findings.append(
                AgentDiagnosticFinding(
                    subsystem: "Command Line", severity: .info,
                    title: "Command line access is off",
                    detail:
                        "Turn it on in Settings -> Advanced -> Command Line if you want external tools to drive Ohm."
                ))
        }

        if let lastAsk = OhmDiagnosticJournal.shared.lastAskFailure() {
            findings.append(
                AgentDiagnosticFinding(
                    subsystem: "Ask", severity: .warning,
                    title: "Recent Ask error (\(lastAsk.category))",
                    detail: lastAsk.summary))
        }

        return (findings, proposals, humanCards)
    }

    private func inspectPermissions(spaceID: UUID?) async -> (
        findings: [AgentDiagnosticFinding],
        humanCards: [AgentHumanActionCard]
    ) {
        var findings: [AgentDiagnosticFinding] = []
        var humanCards: [AgentHumanActionCard] = []

        let permissions = BrowserSystemPermissionMonitor.shared
        await permissions.refresh()
        let notifications = permissions.status(of: .notifications)
        let location = permissions.status(of: .location)
        let axTrusted = AXIsProcessTrusted()
        let screenCapture = CGPreflightScreenCaptureAccess()

        if OhmMacComputer.isEnabled && (!axTrusted || !screenCapture) {
            let missing = [axTrusted ? nil : "Accessibility", screenCapture ? nil : "Screen Recording"].compactMap {
                $0
            }
            findings.append(
                AgentDiagnosticFinding(
                    subsystem: "Permissions", severity: .warning,
                    title: "Computer Use missing macOS permission(s)",
                    detail: "Computer Use is on, but macOS has not granted: \(missing.joined(separator: ", "))."))
            humanCards.append(
                AgentHumanActionCard(
                    title: "Grant macOS Permissions",
                    reason:
                        "Allow \(missing.joined(separator: " and ")) in Settings -> Advanced -> Command Line so Computer Use can control Mac apps.",
                    destination: "advanced",
                    buttonLabel: "Open Advanced"
                ))
        } else {
            findings.append(
                AgentDiagnosticFinding(
                    subsystem: "Permissions", severity: .healthy,
                    title: "macOS Automation Permissions",
                    detail:
                        "Computer Use: \(OhmMacComputer.isEnabled ? "On" : "Off"), Accessibility: \(axTrusted ? "Allowed" : "Not granted"), Screen Recording: \(screenCapture ? "Allowed" : "Not granted")."
                ))
        }

        let passkeyStatus = application.passkeyAccess.status
        if passkeyStatus.isReady {
            findings.append(
                AgentDiagnosticFinding(
                    subsystem: "Passwords", severity: .healthy,
                    title: String(localized: passkeyStatus.title),
                    detail: String(localized: passkeyStatus.detail)))
        } else if passkeyStatus.needsAttention {
            findings.append(
                AgentDiagnosticFinding(
                    subsystem: "Passwords", severity: .warning,
                    title: String(localized: passkeyStatus.title),
                    detail: String(localized: passkeyStatus.detail)))
            humanCards.append(
                AgentHumanActionCard(
                    title: "Enable Passkeys & Passwords",
                    reason: String(localized: passkeyStatus.detail),
                    destination: "passwords",
                    buttonLabel: "Open Passwords"
                ))
        } else {
            findings.append(
                AgentDiagnosticFinding(
                    subsystem: "Passwords", severity: .info,
                    title: String(localized: passkeyStatus.title),
                    detail: String(localized: passkeyStatus.detail)))
        }

        findings.append(
            AgentDiagnosticFinding(
                subsystem: "Permissions", severity: .info,
                title: "System browser permissions",
                detail:
                    "Passkeys: \(passkeyStatus.name), Notifications: \(notifications.isAllowed ? "Allowed" : "Not allowed"), Location: \(location.isAllowed ? "Allowed" : "Not allowed")."
            ))

        return (findings, humanCards)
    }

    private func inspectSyncAndDevices() -> (
        findings: [AgentDiagnosticFinding],
        proposals: [AgentRepairProposal],
        humanCards: [AgentHumanActionCard]
    ) {
        var findings: [AgentDiagnosticFinding] = []
        var proposals: [AgentRepairProposal] = []
        var humanCards: [AgentHumanActionCard] = []

        let syncStatus = application.cloudSync.status
        let hasError = syncStatus.problem != nil || syncStatus.failureMessage != nil
        if syncStatus.conflict != nil {
            findings.append(
                AgentDiagnosticFinding(
                    subsystem: "iCloud Sync", severity: .issue,
                    title: "iCloud Sync has a conflict to resolve",
                    detail:
                        "iCloud has \(syncStatus.observedCloudRecords.map(String.init) ?? "unknown") record(s). Choose which copy to keep in Settings -> Health.",
                    evidence: ["Phase: \(String(localized: syncStatus.phase.title))"]))
            humanCards.append(
                AgentHumanActionCard(
                    title: "Resolve iCloud Sync Conflict",
                    reason: "Only you can choose whether to keep This Mac or iCloud data.",
                    destination: "health",
                    buttonLabel: "Open Health & Sync"
                ))
        } else if hasError {
            findings.append(
                AgentDiagnosticFinding(
                    subsystem: "iCloud Sync", severity: .warning,
                    title: "iCloud Sync reported an error",
                    detail:
                        "Account: \(String(localized: syncStatus.account.title)), status: \(String(localized: syncStatus.phase.title)).",
                    evidence: [syncStatus.failureMessage ?? String(localized: syncStatus.phase.title)]))
            if syncStatus.isEnabled {
                proposals.append(
                    AgentRepairProposal(
                        actionKind: .syncRetry,
                        tier: .confirmable,
                        title: "Retry iCloud Sync Now",
                        summary: "Triggers an immediate sync attempt without overwriting local or iCloud data.",
                        scope: "iCloud Sync",
                        beforeValue: String(localized: syncStatus.phase.title),
                        afterValue: "Sync requested",
                        isUndoable: false
                    ))
            }
        } else {
            findings.append(
                AgentDiagnosticFinding(
                    subsystem: "iCloud Sync", severity: syncStatus.isEnabled ? .healthy : .info,
                    title: syncStatus.isEnabled ? "iCloud Sync healthy" : "iCloud Sync is off",
                    detail:
                        "Account: \(String(localized: syncStatus.account.title)), status: \(String(localized: syncStatus.phase.title))."
                ))
        }

        if let link = application.ohm.intelligence?.deviceLink {
            findings.append(
                AgentDiagnosticFinding(
                    subsystem: "Device Link", severity: .info,
                    title: "Device Link status",
                    detail: "Hosting: \(link.isHosting ? "On" : "Off"), paired devices: \(link.paired.count)."))
        }

        return (findings, proposals, humanCards)
    }

    private func inspectExtensions(space: SpaceModel?) -> (
        findings: [AgentDiagnosticFinding],
        proposals: [AgentRepairProposal]
    ) {
        guard let space else { return ([], []) }
        let installed = core.state.installedExtensions[space.profileID] ?? []
        var findings: [AgentDiagnosticFinding] = []
        var proposals: [AgentRepairProposal] = []

        if installed.isEmpty {
            findings.append(
                AgentDiagnosticFinding(
                    subsystem: "Extensions", severity: .info,
                    title: "No Chromium extensions installed in \(space.settings.name)",
                    detail: "Extensions are not affecting this Space."))
            return (findings, proposals)
        }

        let enabled = installed.filter(\.enabled)
        findings.append(
            AgentDiagnosticFinding(
                subsystem: "Extensions", severity: .info,
                title: "\(enabled.count) of \(installed.count) extension(s) enabled",
                detail: enabled.map(\.name).joined(separator: ", "),
                evidence: installed.map { "\($0.name) (\($0.version)): \($0.enabled ? "enabled" : "disabled")" }))

        for ext in installed where ext.changeable {
            if ext.enabled {
                proposals.append(
                    AgentRepairProposal(
                        actionKind: .extensionDisable,
                        tier: .confirmable,
                        title: "Disable Extension '\(ext.name)'",
                        summary:
                            "Temporarily disables '\(ext.name)' in \(space.settings.name) to test if it is breaking the page.",
                        scope: "Space '\(space.settings.name)'",
                        spaceID: space.id,
                        beforeValue: "Enabled",
                        afterValue: "Disabled",
                        isUndoable: true,
                        parameters: ["extensionID": ext.id, "extensionName": ext.name]
                    ))
            } else {
                proposals.append(
                    AgentRepairProposal(
                        actionKind: .extensionEnable,
                        tier: .confirmable,
                        title: "Re-enable Extension '\(ext.name)'",
                        summary: "Turns '\(ext.name)' back on in \(space.settings.name).",
                        scope: "Space '\(space.settings.name)'",
                        spaceID: space.id,
                        beforeValue: "Disabled",
                        afterValue: "Enabled",
                        isUndoable: true,
                        parameters: ["extensionID": ext.id, "extensionName": ext.name]
                    ))
            }
        }
        return (findings, proposals)
    }

    // MARK: - Actions - Individual Repair Executors

    private func applySiteBlockingRepair(_ proposal: AgentRepairProposal, blocks: Bool) throws -> AgentRepairOutcome {
        guard let spaceID = proposal.spaceID, let host = proposal.host,
            let origin = makeOrigin(
                scheme: proposal.parameters["scheme"] ?? "https",
                host: host,
                port: Int(proposal.parameters["port"] ?? "443") ?? 443)
        else {
            throw BrowserBridgeError.unsupportedAction("Missing site origin for ad-blocking change.")
        }
        let beforeBlocks = (try? core.query(ContentBlockingApplies(spaceID: spaceID, origin: origin))) ?? !blocks
        _ = try core.send(SetSiteContentBlocking(spaceID: spaceID, origin: origin, blocks: blocks))
        if let tabID = proposal.tabID, let target = resolveTargetTab(tabID: tabID) {
            target.page?.performReload(.standard)
        }
        let afterBlocks = (try? core.query(ContentBlockingApplies(spaceID: spaceID, origin: origin))) ?? blocks
        let verified = afterBlocks == blocks
        let undoJSON = encodeUndo(
            UndoPayload(
                actionKind: proposal.actionKind.rawValue,
                tabID: proposal.tabID, spaceID: spaceID, host: host,
                originScheme: origin.scheme, originPort: origin.port,
                previousBool: beforeBlocks, previousEngine: nil, settingID: nil, extensionID: nil))
        return AgentRepairOutcome(
            ok: verified,
            actionKind: proposal.actionKind.rawValue,
            summary: proposal.title,
            scope: proposal.scope,
            beforeValue: beforeBlocks ? "Blocking On" : "Site Exempt",
            afterValue: afterBlocks ? "Blocking On" : "Site Exempt",
            verified: verified,
            verificationDetail: verified
                ? "Ad blocking for \(host) is now \(afterBlocks ? "On" : "Off (exempt)") and the tab is reloading."
                : "Ad blocking state did not match expected value after update.",
            isUndoable: true,
            undoPayloadJSON: undoJSON
        )
    }

    private func applyUnhideElementsRepair(_ proposal: AgentRepairProposal) throws -> AgentRepairOutcome {
        guard let pageURL = proposal.parameters["pageURL"], !pageURL.isEmpty else {
            throw BrowserBridgeError.unsupportedAction("Missing pageURL for unhide elements.")
        }
        _ = try core.send(UnblockElements(pageURL: pageURL))
        if let tabID = proposal.tabID, let target = resolveTargetTab(tabID: tabID) {
            target.page?.performReload(.standard)
        }
        return AgentRepairOutcome(
            ok: true,
            actionKind: proposal.actionKind.rawValue,
            summary: proposal.title,
            scope: proposal.scope,
            beforeValue: proposal.beforeValue,
            afterValue: "Cleared",
            verified: true,
            verificationDetail:
                "Cleared custom element-picker hide rules for \(proposal.host ?? "this site") and reloaded.",
            isUndoable: false
        )
    }

    private func applySwitchEngineRepair(_ proposal: AgentRepairProposal) async throws -> AgentRepairOutcome {
        guard let tabID = proposal.tabID, let target = resolveTargetTab(tabID: tabID), let page = target.page else {
            throw BrowserBridgeError.unsupportedAction("The target tab is no longer open.")
        }
        let beforeKind = page.corePage.state?.engine ?? defaultEngine()
        let beforeName = beforeKind == .chromium ? "chromium" : "webkit"
        let wanted: EngineKind = proposal.parameters["engine"] == "chromium" ? .chromium : .webKit
        _ = page.corePage.move(to: wanted)
        try? await Task.sleep(for: .milliseconds(350))
        let afterKind = application.pages.residentPage(ofTab: tabID)?.corePage.state?.engine ?? wanted
        let verified = afterKind == wanted
        let undoJSON = encodeUndo(
            UndoPayload(
                actionKind: proposal.actionKind.rawValue,
                tabID: tabID, spaceID: target.space.id, host: proposal.host,
                originScheme: nil, originPort: nil,
                previousBool: nil, previousEngine: beforeName, settingID: nil, extensionID: nil))
        return AgentRepairOutcome(
            ok: verified,
            actionKind: proposal.actionKind.rawValue,
            summary: proposal.title,
            scope: proposal.scope,
            beforeValue: beforeKind == .chromium ? "Chromium (Compatibility)" : "WebKit",
            afterValue: afterKind == .chromium ? "Chromium (Compatibility)" : "WebKit",
            verified: verified,
            verificationDetail: verified
                ? "Moved this tab to \(afterKind == .chromium ? "Chromium (Compatibility)" : "WebKit")."
                : "Tab engine did not change as requested.",
            isUndoable: true,
            undoPayloadJSON: undoJSON
        )
    }

    private func applyRememberEngineRepair(_ proposal: AgentRepairProposal) throws -> AgentRepairOutcome {
        guard let spaceID = proposal.spaceID, let host = proposal.host,
            let origin = makeOrigin(
                scheme: proposal.parameters["scheme"] ?? "https",
                host: host,
                port: Int(proposal.parameters["port"] ?? "443") ?? 443)
        else {
            throw BrowserBridgeError.unsupportedAction("Missing site origin for engine rule.")
        }
        let kind: EngineKind = proposal.parameters["engine"] == "chromium" ? .chromium : .webKit
        _ = try core.send(ChooseSiteEngine(spaceID: spaceID, origin: origin, engine: kind))
        let undoJSON = encodeUndo(
            UndoPayload(
                actionKind: proposal.actionKind.rawValue,
                tabID: proposal.tabID, spaceID: spaceID, host: host,
                originScheme: origin.scheme, originPort: origin.port,
                previousBool: nil, previousEngine: nil, settingID: nil, extensionID: nil))
        return AgentRepairOutcome(
            ok: true,
            actionKind: proposal.actionKind.rawValue,
            summary: proposal.title,
            scope: proposal.scope,
            beforeValue: proposal.beforeValue,
            afterValue: proposal.afterValue,
            verified: true,
            verificationDetail: "Saved per-site engine rule for \(host).",
            isUndoable: true,
            undoPayloadJSON: undoJSON
        )
    }

    private func applyForgetEngineRepair(_ proposal: AgentRepairProposal) throws -> AgentRepairOutcome {
        guard let host = proposal.host,
            let origin = makeOrigin(
                scheme: proposal.parameters["scheme"] ?? "https",
                host: host,
                port: Int(proposal.parameters["port"] ?? "443") ?? 443)
        else {
            throw BrowserBridgeError.unsupportedAction("Missing site origin for forgetting engine rule.")
        }
        _ = try core.send(ForgetEngineRule(origin: origin))
        let undoJSON = encodeUndo(
            UndoPayload(
                actionKind: proposal.actionKind.rawValue,
                tabID: proposal.tabID, spaceID: proposal.spaceID, host: host,
                originScheme: origin.scheme, originPort: origin.port,
                previousBool: nil, previousEngine: proposal.parameters["engine"], settingID: nil, extensionID: nil))
        return AgentRepairOutcome(
            ok: true,
            actionKind: proposal.actionKind.rawValue,
            summary: proposal.title,
            scope: proposal.scope,
            beforeValue: proposal.beforeValue,
            afterValue: "Default engine",
            verified: true,
            verificationDetail: "Removed remembered engine override for \(host).",
            isUndoable: true,
            undoPayloadJSON: undoJSON
        )
    }

    private func applyReloadAndRetestRepair(_ proposal: AgentRepairProposal) async throws -> AgentRepairOutcome {
        guard let tabID = proposal.tabID, let target = resolveTargetTab(tabID: tabID), let page = target.page else {
            throw BrowserBridgeError.unsupportedAction("The target tab is no longer open.")
        }
        _ = page.enginePage.observeActivity(true)
        page.performReload(.standard)
        try? await Task.sleep(for: .seconds(2))
        let failure = application.pages.residentPage(ofTab: tabID)?.webContentFailureMessage
        let verified = failure == nil || failure?.isEmpty == true
        return AgentRepairOutcome(
            ok: true,
            actionKind: proposal.actionKind.rawValue,
            summary: proposal.title,
            scope: proposal.scope,
            beforeValue: proposal.beforeValue,
            afterValue: verified
                ? "Loaded without page error" : "Error: \(OhmDiagnosticJournal.sanitize(failure ?? ""))",
            verified: verified,
            verificationDetail: verified
                ? "Reloaded and confirmed no page load error."
                : "Page still failed after reload: \(OhmDiagnosticJournal.sanitize(failure ?? "")).",
            isUndoable: false
        )
    }

    private func applyClearSiteCacheRepair(_ proposal: AgentRepairProposal) async throws -> AgentRepairOutcome {
        guard let host = proposal.host,
            let space = unlockedSpaces().first(where: { $0.id == proposal.spaceID }) ?? unlockedSpaces().first
        else {
            throw BrowserBridgeError.unsupportedAction("Missing host or unlocked Space for cache clearing.")
        }
        let ok = await core.deleteData(
            DeleteSiteData(
                requestID: UUID(), profileID: space.profileID, ephemeral: false,
                hosts: [host], categories: [.cache]))
        if let tabID = proposal.tabID, let target = resolveTargetTab(tabID: tabID) {
            target.page?.performReload(.standard)
        }
        return AgentRepairOutcome(
            ok: ok,
            actionKind: proposal.actionKind.rawValue,
            summary: proposal.title,
            scope: proposal.scope,
            beforeValue: "Cached assets",
            afterValue: ok ? "Cache cleared (cookies preserved)" : "Failed",
            verified: ok,
            verificationDetail: ok
                ? "Cleared cached files for \(host) without touching cookies or sign-in sessions, then reloaded."
                : "Cache deletion did not finish cleanly.",
            isUndoable: false
        )
    }

    private func applyResetSitePermissionRepair(_ proposal: AgentRepairProposal) throws -> AgentRepairOutcome {
        guard let rawID = proposal.parameters["recordID"], let recordID = UUID(uuidString: rawID) else {
            throw BrowserBridgeError.unsupportedAction("Missing permission record ID.")
        }
        _ = try core.send(ResetSitePermission(recordID: recordID))
        return AgentRepairOutcome(
            ok: true,
            actionKind: proposal.actionKind.rawValue,
            summary: proposal.title,
            scope: proposal.scope,
            beforeValue: proposal.beforeValue,
            afterValue: "Ask",
            verified: true,
            verificationDetail: "Reset saved site permission back to Ask.",
            isUndoable: false
        )
    }

    private func applyRefreshFilterListsRepair(_ proposal: AgentRepairProposal) throws -> AgentRepairOutcome {
        _ = try core.send(RefreshFilterLists())
        return AgentRepairOutcome(
            ok: true,
            actionKind: proposal.actionKind.rawValue,
            summary: proposal.title,
            scope: proposal.scope,
            beforeValue: proposal.beforeValue,
            afterValue: "Refreshing filter lists",
            verified: true,
            verificationDetail: "Requested fresh downloads for enabled ad-block filter lists.",
            isUndoable: false
        )
    }

    private func applySafeSettingRepair(_ proposal: AgentRepairProposal) throws -> AgentRepairOutcome {
        guard let settingID = proposal.parameters["settingID"],
            let descriptor = Self.safeSettings.first(where: { $0.id == settingID }),
            let workspaceID = primaryWorkspaceID()
        else {
            throw BrowserBridgeError.unsupportedAction(
                "Setting '\(proposal.parameters["settingID"] ?? "")' is not in the safe repair allowlist.")
        }
        let prefs = core.state.workspaces[workspaceID]?.appPreferences ?? .default
        let before = descriptor.read(prefs)
        let targetValue: Bool
        if proposal.actionKind == .settingReset {
            targetValue = descriptor.defaultValue
        } else {
            targetValue = proposal.parameters["value"] == "true"
        }
        _ = try core.send(
            SetAppPreferenceSwitch(workspaceID: workspaceID, choice: descriptor.choice, isOn: targetValue))
        let afterPrefs = core.state.workspaces[workspaceID]?.appPreferences ?? prefs
        let after = descriptor.read(afterPrefs)
        let verified = after == targetValue
        let undoJSON = encodeUndo(
            UndoPayload(
                actionKind: proposal.actionKind.rawValue,
                tabID: nil, spaceID: nil, host: nil,
                originScheme: nil, originPort: nil,
                previousBool: before, previousEngine: nil, settingID: settingID, extensionID: nil))
        return AgentRepairOutcome(
            ok: verified,
            actionKind: proposal.actionKind.rawValue,
            summary: proposal.title,
            scope: proposal.scope,
            beforeValue: before ? "On" : "Off",
            afterValue: after ? "On" : "Off",
            verified: verified,
            verificationDetail: verified
                ? "Updated '\(descriptor.title)' from \(before ? "On" : "Off") to \(after ? "On" : "Off")."
                : "Setting value did not match expected state after update.",
            isUndoable: true,
            undoPayloadJSON: undoJSON
        )
    }

    private func applyExtensionRepair(_ proposal: AgentRepairProposal, enable: Bool) throws -> AgentRepairOutcome {
        guard let spaceID = proposal.spaceID, let extensionID = proposal.parameters["extensionID"] else {
            throw BrowserBridgeError.unsupportedAction("Missing extension target.")
        }
        _ = try core.send(
            ChangeExtension(
                spaceID: spaceID, extensionID: extensionID,
                change: enable ? .enable : .disable))
        let undoJSON = encodeUndo(
            UndoPayload(
                actionKind: proposal.actionKind.rawValue,
                tabID: proposal.tabID, spaceID: spaceID, host: proposal.host,
                originScheme: nil, originPort: nil,
                previousBool: !enable, previousEngine: nil, settingID: nil, extensionID: extensionID))
        return AgentRepairOutcome(
            ok: true,
            actionKind: proposal.actionKind.rawValue,
            summary: proposal.title,
            scope: proposal.scope,
            beforeValue: enable ? "Disabled" : "Enabled",
            afterValue: enable ? "Enabled" : "Disabled",
            verified: true,
            verificationDetail:
                "\(enable ? "Enabled" : "Disabled") extension '\(proposal.parameters["extensionName"] ?? extensionID)'.",
            isUndoable: true,
            undoPayloadJSON: undoJSON
        )
    }

    // MARK: - Helpers

    private func defaultEngine() -> EngineKind {
        core.state.engines?.engines.first(where: \.isDefault)?.kind ?? .webKit
    }

    private func makeOrigin(from url: URL) -> SiteOrigin? {
        guard let scheme = url.scheme?.lowercased(), let host = url.host?.lowercased(), !host.isEmpty else {
            return nil
        }
        let defaultPort = scheme == "http" ? 80 : 443
        return SiteOrigin(scheme: scheme, host: host, port: url.port ?? defaultPort)
    }

    private func makeOrigin(scheme: String, host: String, port: Int) -> SiteOrigin? {
        let cleanHost = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !cleanHost.isEmpty else { return nil }
        return SiteOrigin(scheme: scheme.lowercased(), host: cleanHost, port: port)
    }

    private func blockedRequestKind(named raw: String) -> BlockedRequestKind {
        BlockedRequestKind.all.first(where: { $0.name == raw.lowercased() }) ?? .document
    }

    private func encodeUndo(_ payload: UndoPayload) -> String? {
        guard let data = try? JSONEncoder().encode(payload) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private func deduplicatedCards(_ cards: [AgentHumanActionCard]) -> [AgentHumanActionCard] {
        var seen: Set<String> = []
        return cards.filter { seen.insert("\($0.destination)|\($0.title)").inserted }
    }
}
