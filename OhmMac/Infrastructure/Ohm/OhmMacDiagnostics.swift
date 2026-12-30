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

        init(
            _ id: String, _ page: String, _ title: String, _ choice: AppPreferenceSwitch,
            _ read: @escaping (AppPreferences) -> Bool
        ) {
            (self.id, self.page, self.title, self.choice, self.read, self.defaultValue) = (
                id, page, title, choice, read, read(.default)
            )
        }
    }

    private struct UndoPayload: Codable {
        var actionKind: String
        var tabID: UUID?
        var spaceID: UUID?
        var host: String?
        var originScheme: String?
        var originPort: Int?
        var previousBool: Bool?
        var previousEngine: String?
        var settingID: String?
        var extensionID: String?
    }

    private struct RepairDescriptor {
        let apply: @MainActor (OhmMacDiagnosticsService, AgentRepairProposal) async throws -> AgentRepairOutcome
        let undo:
            (@MainActor (OhmMacDiagnosticsService, OhmRepairRecord, UndoPayload) async throws -> AgentRepairOutcome)?

        init(
            apply:
                @escaping @MainActor (OhmMacDiagnosticsService, AgentRepairProposal) async throws -> AgentRepairOutcome,
            undo: (
                @MainActor (OhmMacDiagnosticsService, OhmRepairRecord, UndoPayload) async throws -> AgentRepairOutcome
            )? =
                nil
        ) {
            (self.apply, self.undo) = (apply, undo)
        }
    }

    private struct ProbeResult {
        var findings: [AgentDiagnosticFinding] = []
        var proposals: [AgentRepairProposal] = []
        var humanCards: [AgentHumanActionCard] = []
        var readings: [AgentSettingReading] = []
        var explanation: AgentAdBlockExplanation?
        var host: String?
        var engineName: String?
        var repeatWarning: String?

        mutating func merge(_ other: ProbeResult) {
            findings.append(contentsOf: other.findings)
            proposals.append(contentsOf: other.proposals)
            humanCards.append(contentsOf: other.humanCards)
            readings.append(contentsOf: other.readings)
            if explanation == nil { explanation = other.explanation }
            if let host = other.host { self.host = host }
            if let engineName = other.engineName { self.engineName = engineName }
            if let repeatWarning = other.repeatWarning { self.repeatWarning = repeatWarning }
        }
    }

    private struct ResolvedTarget {
        let space: SpaceModel
        let tab: TabStateModel
        let page: BrowserPage?
        let url: URL?
    }

    // MARK: - Static Variables

    private static let safeSettings: [SettingDescriptor] = [
        SettingDescriptor(
            "offersTranslation", "General", "Offer Page Translation", .offersTranslation, \.offersTranslation),
        SettingDescriptor(
            "automaticallyTranslates", "General", "Automatically Translate Pages", .automaticallyTranslates,
            \.automaticallyTranslates),
        SettingDescriptor(
            "checksSpelling", "General", "Check Spelling While Typing", .checksSpelling, \.checksSpelling),
        SettingDescriptor(
            "automaticallyEntersPictureInPicture", "Media", "Auto Picture in Picture",
            .automaticallyEntersPictureInPicture, \.automaticallyEntersPictureInPicture),
        SettingDescriptor(
            "floatsVideoOnAppSwitch", "Media", "Float Video on App Switch", .floatsVideoOnAppSwitch,
            \.floatsVideoOnAppSwitch),
        SettingDescriptor(
            "floatsVideoOnDesktopSwitch", "Media", "Float Video on Desktop Switch", .floatsVideoOnDesktopSwitch,
            \.floatsVideoOnDesktopSwitch),
        SettingDescriptor("floatsMutedVideo", "Media", "Float Muted Videos", .floatsMutedVideo, \.floatsMutedVideo),
        SettingDescriptor(
            "redocksVideoOnFocus", "Media", "Redock Video on Tab Focus", .redocksVideoOnFocus, \.redocksVideoOnFocus),
        SettingDescriptor(
            "automaticallyShowsDeveloperToolbar", "Advanced", "Show Developer Toolbar",
            .automaticallyShowsDeveloperToolbar, \.automaticallyShowsDeveloperToolbar),
        SettingDescriptor("confirmsQuit", "General", "Confirm Before Quitting", .confirmsQuit, \.confirmsQuit),
        SettingDescriptor(
            "newTabsJoinFolder", "Tabs", "New Tabs Join Current Folder", .newTabsJoinFolder, \.newTabsJoinFolder),
        SettingDescriptor(
            "unloadedSavedTabsStay", "Tabs", "Keep Unloaded Saved Tabs", .unloadedSavedTabsStay,
            \.unloadedSavedTabsStay),
        SettingDescriptor(
            "savedTabFaviconReturnsToSavedURL", "Tabs", "Saved Tab Icon Returns Home",
            .savedTabFaviconReturnsToSavedURL, \.savedTabFaviconReturnsToSavedURL),
        SettingDescriptor(
            "splitFocusFollowsMouse", "Tabs", "Split View Focus Follows Mouse", .splitFocusFollowsMouse,
            \.splitFocusFollowsMouse),
        SettingDescriptor(
            "showsRecentTabs", "Command Palette", "Show Recent Tabs in Palette", .showsRecentTabs, \.showsRecentTabs),
        SettingDescriptor(
            "searchesSitesWithTab", "Search", "Search Sites with Tab Key", .searchesSitesWithTab,
            \.palette.searchesSitesWithTab),
        SettingDescriptor(
            "showsPaletteTopHit", "Command Palette", "Show Palette Top Hit", .showsPaletteTopHit, \.palette.showsTopHit),
        SettingDescriptor(
            "prefersOpenTabs", "Command Palette", "Prefer Open Tabs in Palette", .prefersOpenTabs,
            \.palette.prefersOpenTabs),
        SettingDescriptor(
            "showsPaletteReasons", "Command Palette", "Show Palette Match Reasons", .showsPaletteReasons,
            \.palette.showsReasons),
        SettingDescriptor(
            "prefersSitesOverSearch", "Command Palette", "Prefer Sites Over Search", .prefersSitesOverSearch,
            \.palette.prefersSitesOverSearch),
        SettingDescriptor(
            "completesInline", "Command Palette", "Inline URL Autocomplete", .completesInline,
            \.palette.completesInline),
        SettingDescriptor(
            "learnsPaletteChoices", "Command Palette", "Learn Palette Choices", .learnsPaletteChoices,
            \.palette.learnsChoices),
        SettingDescriptor("showsNowPlaying", "Media", "Show Now Playing Controls", .showsNowPlaying) {
            !$0.hidesNowPlaying
        },
    ]

    /// Where the person manages the servers, which Ohm's agents otherwise say it doesn't have.
    private static let mcpServersPlace =
        "Ohm's agents can use external MCP servers. You add, change and turn them on in Settings → Agents → MCP Servers, "
        + "which also lists those your other agents use, under Found in Your Agents."

    private static let siteBlockingRepair = RepairDescriptor(
        apply: { try $0.applySiteBlocking($1, blocks: $1.actionKind == .siteReblock) },
        undo: { try $0.undoSiteBlocking($1, $2) })
    private static let settingRepair = RepairDescriptor(
        apply: { try $0.applySafeSetting($1) },
        undo: { try $0.undoSafeSetting($1, $2) })
    private static let extensionRepair = RepairDescriptor(
        apply: { try $0.applyExtension($1, enable: $1.actionKind == .extensionEnable) },
        undo: { try $0.undoExtension($1, $2) })

    private static let repairs: [OhmRepairActionKind: RepairDescriptor] = [
        .siteUnblock: siteBlockingRepair,
        .siteReblock: siteBlockingRepair,
        .siteUnhideElements: RepairDescriptor(apply: { try $0.applyUnhideElements($1) }),
        .siteSwitchEngine: RepairDescriptor(
            apply: { try await $0.applySwitchEngine($1) },
            undo: { try $0.undoSwitchEngine($1, $2) }),
        .siteRememberEngine: RepairDescriptor(
            apply: { try $0.applyRememberEngine($1) },
            undo: { try $0.undoRememberEngine($1, $2) }),
        .siteForgetEngine: RepairDescriptor(
            apply: { try $0.applyForgetEngine($1) },
            undo: { try $0.undoForgetEngine($1, $2) }),
        .siteReloadAndRetest: RepairDescriptor(apply: { try await $0.applyReloadAndRetest($1) }),
        .siteClearCache: RepairDescriptor(apply: { try await $0.applyClearSiteCache($1) }),
        .siteResetPermission: RepairDescriptor(apply: { try $0.applyResetSitePermission($1) }),
        .adblockRefreshLists: RepairDescriptor(apply: { try $0.applyRefreshFilterLists($1) }),
        .settingUpdate: settingRepair,
        .settingReset: settingRepair,
        .extensionDisable: extensionRepair,
        .extensionEnable: extensionRepair,
        .syncRetry: RepairDescriptor(apply: { await $0.applySyncRetry($1) }),
        .cliRepairSymlink: RepairDescriptor(apply: { try $0.applyRepairSymlink($1) }),
        .cliUpdateSkills: RepairDescriptor(apply: { try await $0.applyUpdateSkills($1) }),
        .bugReportDraft: RepairDescriptor(apply: { $0.applyBugReportDraft($1) }),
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
        let target = resolveTargetTab(tabID: request.tabID)
        var result = ProbeResult()

        if includeAll || scope == "site" {
            result.merge(
                await inspectSite(
                    target: target, testURL: request.testURL, initiator: request.initiator,
                    resourceType: request.resourceType, reloadToCapture: request.reloadToCapture))
        }
        if includeAll || scope == "adblock" {
            result.merge(
                inspectAdBlocker(
                    target: target, testURL: request.testURL, initiator: request.initiator,
                    resourceType: request.resourceType))
        }
        if includeAll || scope == "settings" || request.settingQuery != nil {
            result.merge(inspectSettings(query: request.settingQuery))
        }
        if includeAll || scope == "harnesses" { result.merge(await inspectHarnesses()) }
        if includeAll || scope == "permissions" { result.merge(await inspectPermissions()) }
        if includeAll || scope == "sync" { result.merge(inspectSyncAndDevices()) }
        if includeAll || scope == "extensions" {
            result.merge(inspectExtensions(space: target?.space ?? unlockedSpaces().first))
        }

        let recentEvents = OhmDiagnosticJournal.shared.recentEvents(limit: scope == "logs" ? 60 : 25)
        let recentRepairs = OhmDiagnosticJournal.shared.recentRepairs(limit: 20)
        var bugDraft: OhmBugReportBuilder.Draft?
        if scope == "bug_report" || result.repeatWarning != nil {
            bugDraft = buildBugReportDraft(
                symptom: request.symptom ?? result.repeatWarning ?? "User-reported issue in Ohm",
                activeHost: result.host, activeEngine: result.engineName)
            if scope != "bug_report", bugDraft != nil {
                result.proposals.append(
                    proposal(
                        .bugReportDraft, title: "Draft Redacted Bug Report",
                        summary:
                            "Prepare a local, secret-scrubbed bug report and GitHub issue link without uploading anything.",
                        scope: "Local draft only", host: result.host, before: "No report",
                        after: "Local Markdown draft + GitHub link", undoable: false,
                        parameters: ["symptom": request.symptom ?? result.repeatWarning ?? "Repeated workaround needed"]
                    ))
            }
        }

        return AgentDiagnoseReport(
            scope: scope, summary: Self.summarize(result.findings), findings: result.findings,
            adBlockExplanation: result.explanation, settings: result.readings, proposals: result.proposals,
            humanCards: Self.deduplicatedCards(result.humanCards), recentEvents: recentEvents,
            recentRepairs: recentRepairs, bugReport: bugDraft, repeatWorkaroundWarning: result.repeatWarning)
    }

    /// Generates a local, secret-scrubbed bug report ready for the person to review or copy.
    func buildBugReportDraft(
        symptom: String, activeHost: String? = nil, activeEngine: String? = nil
    ) -> OhmBugReportBuilder.Draft {
        let info = Bundle.main.infoDictionary
        let appVersion =
            "\(info?["CFBundleShortVersionString"] as? String ?? "dev") (\(info?["CFBundleVersion"] as? String ?? "0"))"
        let filterSummary = (try? core.query(GetFilterLists())).map { lists in
            let failing = lists.lists.filter { $0.isOn && $0.health.isFailure }.map(\.list.name)
            return "on=\(lists.isOn), failing=\(failing.isEmpty ? "none" : failing.joined(separator: ","))"
        }
        let syncStatus = application.cloudSync.status
        let hasError = syncStatus.problem != nil || syncStatus.failureMessage != nil
        let syncSummary =
            "enabled=\(syncStatus.isEnabled), phase=\(String(localized: syncStatus.phase.title)), error=\(hasError), conflict=\(syncStatus.conflict != nil)"
        return OhmBugReportBuilder.build(
            OhmBugReportBuilder.Input(
                title: "Ohm issue\(activeHost.map { " on \($0)" } ?? "")",
                symptom: symptom, appVersion: appVersion,
                osVersion: ProcessInfo.processInfo.operatingSystemVersionString,
                activeHost: activeHost, activeEngine: activeEngine,
                adBlockSummary: filterSummary, syncSummary: syncSummary,
                recentEvents: OhmDiagnosticJournal.shared.recentEvents(limit: 20),
                attemptedRepairs: OhmDiagnosticJournal.shared.recentRepairs(limit: 10)))
    }

    // MARK: - Actions - Repairing

    func applyRepair(_ proposal: AgentRepairProposal) async throws -> AgentRepairOutcome {
        guard let descriptor = Self.repairs[proposal.actionKind] else {
            throw BrowserBridgeError.unsupportedAction("Repair '\(proposal.actionKind.rawValue)' is not supported.")
        }
        return try await descriptor.apply(self, proposal)
    }

    func undoRepair(_ record: OhmRepairRecord) async throws -> AgentRepairOutcome {
        guard let payloadString = record.undoPayloadJSON,
            let data = payloadString.data(using: .utf8),
            let payload = try? JSONDecoder().decode(UndoPayload.self, from: data)
        else {
            throw BrowserBridgeError.unsupportedAction("This repair has no structured undo payload.")
        }
        guard let kind = OhmRepairActionKind(rawValue: payload.actionKind),
            let undo = Self.repairs[kind]?.undo
        else {
            throw BrowserBridgeError.unsupportedAction("Undo is not supported for '\(payload.actionKind)'.")
        }
        return try await undo(self, record, payload)
    }

    // MARK: - Actions - Subsystem Probes

    private func inspectSite(
        target: ResolvedTarget?, testURL: String?, initiator: String?, resourceType: String?, reloadToCapture: Bool
    ) async -> ProbeResult {
        guard let target else {
            return ProbeResult(findings: [
                finding(
                    "Site", .info, "No active web tab",
                    "Open a non-private web tab to diagnose page loading, ad blocking, or engine issues.")
            ])
        }

        var result = ProbeResult()
        let urlString = target.url?.absoluteString ?? ""
        let host = target.url?.host?.lowercased()
        let origin = target.url.flatMap(makeOrigin(from:))
        let currentEngine = target.page?.corePage.state?.engine ?? defaultEngine()
        let engineLabel = Self.engineLabel(currentEngine)
        let hasChromium = core.state.engines?.engines.contains(where: { $0.kind == .chromium }) ?? false
        (result.host, result.engineName) = (host, engineLabel)

        if reloadToCapture, let page = target.page {
            _ = page.enginePage.observeActivity(true)
            page.performReload(.standard)
            try? await Task.sleep(for: .seconds(2))
        }

        var evidence = ["Engine: \(engineLabel)"]
        if let host { evidence.append("Host: \(host)") }
        if let failure = target.page?.webContentFailureMessage, !failure.isEmpty {
            let clean = OhmDiagnosticJournal.sanitize(failure)
            evidence.append("Load error: \(clean)")
            result.findings.append(
                finding("Site", .issue, "Page failed to load on \(host ?? "current tab")", clean, evidence: evidence))
        }
        if let host {
            let crashes = OhmDiagnosticJournal.shared.crashCount(forHost: host)
            if crashes > 0 {
                result.findings.append(
                    finding(
                        "Site", .warning, "Repeated renderer crashes on \(host)",
                        "This session recorded \(crashes) renderer crash(es) for \(host).",
                        evidence: ["Crash count: \(crashes)", "Current engine: \(engineLabel)"]))
            }
        }

        let blockingGlobal = (try? core.query(ContentBlockingApplies(spaceID: target.space.id, origin: nil))) ?? false
        let blockingOnSite =
            (try? core.query(ContentBlockingApplies(spaceID: target.space.id, origin: origin))) ?? false
        evidence.append("Ad blocking: \(blockingOnSite ? "Active" : (blockingGlobal ? "Exempt for site" : "Off"))")

        if let dryRunTarget = testURL ?? (urlString.isEmpty ? nil : urlString) {
            let source = initiator ?? (urlString.isEmpty ? dryRunTarget : urlString)
            if let explained = explainBlockedRequest(
                spaceID: target.space.id, url: dryRunTarget, source: source, resourceType: resourceType)
            {
                result.explanation = explained
                if explained.shouldBlock {
                    let ruleNote = explained.matchedFilter.map { "Rule `\($0)`" } ?? "Matching filter rule"
                    let listNote = explained.matchedListName.map { " in \($0)" } ?? ""
                    result.findings.append(
                        finding(
                            "Ad Blocker", .warning, "Request blocked by Ohm Ad Blocker",
                            "\(ruleNote)\(listNote) blocks \(OhmDiagnosticJournal.sanitize(dryRunTarget)).",
                            evidence: [
                                "Verdict: \(explained.verdict)",
                                "List: \(explained.matchedListName ?? "Unknown")",
                                "Filter: \(explained.matchedFilter ?? "Unknown")",
                            ]))
                }
            }
        }

        if let origin {
            let records = (core.state.sitePermissions[target.space.id] ?? []).filter { $0.origin == origin }
            for record in records {
                let decisionName = String(describing: record.decision)
                result.findings.append(
                    finding(
                        "Site Permissions", .info, "\(record.permission.name) permission for \(origin.host)",
                        "Current site decision: \(decisionName).",
                        evidence: ["Space: \(target.space.settings.name)", "Decision: \(decisionName)"]))
                result.proposals.append(
                    proposal(
                        .siteResetPermission, title: "Reset \(record.permission.name) Permission for \(origin.host)",
                        summary:
                            "Resets \(origin.host)'s saved \(record.permission.name) decision back to Ask (never grants silently).",
                        scope: "Space '\(target.space.settings.name)'", host: origin.host, target: target,
                        before: decisionName, after: "Ask", undoable: false,
                        parameters: ["recordID": record.id.uuidString]))
            }
        }

        if let host, let origin {
            let originParams = ["scheme": origin.scheme, "port": String(origin.port)]
            if blockingOnSite {
                result.proposals.append(
                    proposal(
                        .siteUnblock, title: "Allow Ads & Trackers on \(host)",
                        summary:
                            "Adds a site exception for \(host) and reloads the tab so you can test if ad blocking caused the breakage.",
                        scope: "All Spaces for \(host)", host: host, target: target, before: "Blocking On",
                        after: "Site Exempt", parameters: originParams))
            } else if blockingGlobal {
                result.proposals.append(
                    proposal(
                        .siteReblock, title: "Re-enable Ad Blocker on \(host)",
                        summary: "Removes the site exception for \(host) and restores ad blocking.",
                        scope: "All Spaces for \(host)", host: host, target: target, before: "Site Exempt",
                        after: "Blocking On", parameters: originParams))
            }
            if !urlString.isEmpty {
                result.proposals.append(
                    proposal(
                        .siteUnhideElements, title: "Restore Hidden Elements on \(host)",
                        summary: "Clears custom element-picker hide rules saved for \(host).",
                        scope: "All Spaces for \(host)", host: host, target: target,
                        before: "Custom hidden elements active", after: "Element hide rules cleared", undoable: false,
                        parameters: ["pageURL": urlString]))
            }
            if hasChromium {
                let targetEngine = currentEngine == .chromium ? "webkit" : "chromium"
                let targetTitle = targetEngine == "chromium" ? "Chromium (Compatibility)" : "WebKit"
                let currentName = Self.engineName(currentEngine)
                result.proposals.append(
                    proposal(
                        .siteSwitchEngine, title: "Try \(targetTitle) on This Tab",
                        summary:
                            "Switches only this tab to \(targetTitle) without changing your permanent site rules.",
                        scope: "This tab only", host: host, target: target, before: engineLabel, after: targetTitle,
                        parameters: ["engine": targetEngine]))
                let hasRule =
                    (try? core.query(GetEnginePreferences()))?.rules.contains(where: { $0.origin == origin }) ?? false
                let ruleParams = originParams.merging(["engine": currentName]) { _, new in new }
                if !hasRule && currentEngine != defaultEngine() {
                    result.proposals.append(
                        proposal(
                            .siteRememberEngine, title: "Always Open \(host) in \(engineLabel)",
                            summary: "Saves a site rule so \(host) always uses \(engineLabel).",
                            scope: "Site rule for \(host)", host: host, target: target, before: "Default engine",
                            after: engineLabel, parameters: ruleParams))
                } else if hasRule {
                    result.proposals.append(
                        proposal(
                            .siteForgetEngine, title: "Reset Engine Rule for \(host)",
                            summary:
                                "Forgets the saved engine override for \(host) and returns to your default engine.",
                            scope: "Site rule for \(host)", host: host, target: target, before: engineLabel,
                            after: "Default engine", parameters: ruleParams))
                }
            }
            result.proposals.append(
                proposal(
                    .siteClearCache, title: "Clear Cache for \(host)",
                    summary: "Clears cached files for \(host) without touching cookies or signing you out.",
                    scope: "Cache only for \(host)", host: host, target: target, before: "Cached assets present",
                    after: "Cache cleared (cookies kept)", undoable: false))
            result.proposals.append(
                proposal(
                    .siteReloadAndRetest, title: "Reload and Recheck \(host)",
                    summary:
                        "Reloads this tab with fresh console/network capture to confirm whether the page loads cleanly.",
                    scope: "This tab only", host: host, target: target, before: "Unverified",
                    after: "Reloaded & checked", undoable: false))
        }

        if result.findings.isEmpty {
            result.findings.append(
                finding(
                    "Site", .healthy, "Active tab ready (\(host ?? "page"))",
                    "Running in \(engineLabel); ad blocking is \(blockingOnSite ? "active" : "off/exempt").",
                    evidence: evidence))
        }
        if let host {
            let switches = OhmDiagnosticJournal.shared.repeatedWorkaroundCount(
                forHost: host, actionKind: OhmRepairActionKind.siteSwitchEngine.rawValue)
            let unblocks = OhmDiagnosticJournal.shared.repeatedWorkaroundCount(
                forHost: host, actionKind: OhmRepairActionKind.siteUnblock.rawValue)
            if switches >= 2 || unblocks >= 2 {
                result.repeatWarning =
                    "Ohm has needed repeated workarounds on \(host) (\(switches) engine switch(es), \(unblocks) ad-block exception(s)). This may be an Ohm or engine bug worth reporting."
            }
        }
        return result
    }

    private func inspectAdBlocker(
        target: ResolvedTarget?, testURL: String?, initiator: String?, resourceType: String?
    ) -> ProbeResult {
        var result = ProbeResult()
        if let lists = try? core.query(GetFilterLists()) {
            let enabledCatalog = lists.lists.filter(\.isOn)
            let failing =
                enabledCatalog.filter(\.health.isFailure).map(\.list.name)
                + lists.customLists.filter { $0.list.isOn && $0.health.isFailure }.map(\.title)
            let exceptions = (try? core.query(GetSiteContentBlocking())) ?? []
            if !failing.isEmpty {
                result.findings.append(
                    finding(
                        "Ad Blocker", .warning, "\(failing.count) filter list(s) failed to update",
                        "Ohm is still using the previous copy for: \(failing.joined(separator: ", ")).",
                        evidence: ["Enabled: \(lists.isOn)", "Site exceptions: \(exceptions.count)"]))
                result.proposals.append(
                    proposal(
                        .adblockRefreshLists, title: "Refresh Ad-Block Filter Lists",
                        summary: "Fetches fresh copies of enabled filter lists and recompiles content rules.",
                        scope: "All Spaces", before: "\(failing.count) list(s) failing", after: "Refresh requested",
                        undoable: false))
            } else {
                let customCount = lists.customLists.filter(\.list.isOn).count
                result.findings.append(
                    finding(
                        "Ad Blocker", lists.isOn ? .healthy : .info,
                        lists.isOn ? "Ad blocker active" : "Ad blocker is off",
                        "\(enabledCatalog.count) built-in \(enabledCatalog.count == 1 ? "list" : "lists"), \(customCount) custom, \(exceptions.count) site \(exceptions.count == 1 ? "exception" : "exceptions").",
                        evidence: ["Enabled: \(lists.isOn)", "Customized: \(lists.isCustomized)"]))
            }
        }
        if let testURL, let space = target?.space ?? unlockedSpaces().first {
            let source = initiator ?? target?.url?.absoluteString ?? testURL
            result.explanation = explainBlockedRequest(
                spaceID: space.id, url: testURL, source: source, resourceType: resourceType)
        }
        return result
    }

    private func inspectSettings(query: String?) -> ProbeResult {
        let prefs = core.state.workspaces.values.first(where: \.kind.keepsAppPreferences)?.appPreferences ?? .default
        let needle = query?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        let hasQuery = !needle.isEmpty
        var result = ProbeResult()

        for descriptor in Self.safeSettings {
            guard !hasQuery || Self.matches(needle, descriptor.title, descriptor.id, descriptor.page) else { continue }
            let current = descriptor.read(prefs)
            let isCustomized = current != descriptor.defaultValue
            result.readings.append(
                AgentSettingReading(
                    id: descriptor.id, page: descriptor.page, title: descriptor.title, value: current ? "On" : "Off",
                    isCustomized: isCustomized, safetyTier: .confirmable, canReset: isCustomized,
                    note: isCustomized ? "Changed from default (\(descriptor.defaultValue ? "On" : "Off"))" : nil))
            guard hasQuery else { continue }
            result.proposals.append(
                proposal(
                    .settingUpdate, title: "\(current ? "Turn Off" : "Turn On") \(descriptor.title)",
                    summary: "Updates '\(descriptor.title)' in Ohm Settings.", scope: "All Spaces",
                    before: current ? "On" : "Off", after: current ? "Off" : "On",
                    parameters: ["settingID": descriptor.id, "value": current ? "false" : "true"]))
            if isCustomized {
                result.proposals.append(
                    proposal(
                        .settingReset, title: "Reset \(descriptor.title) to Default",
                        summary: "Restores '\(descriptor.title)' back to its shipping default.", scope: "All Spaces",
                        before: current ? "On" : "Off", after: descriptor.defaultValue ? "On" : "Off",
                        parameters: ["settingID": descriptor.id]))
            }
        }

        let humanOnly: [(id: String, page: String, title: String, value: String, dest: String)] = [
            ("trustDial", "Agents", "Ask Trust Level", OhmAskTrust.saved.dial.rawValue, "aiAndMemory"),
            (
                "computerUse", "Agents", "Computer Use (Mac Apps)", OhmMacComputer.isEnabled ? "On" : "Off",
                "aiAndMemory"
            ),
            (
                "defaultEngine", "General", "Default Engine", defaultEngine() == .chromium ? "Chromium" : "WebKit",
                "general"
            ),
        ]
        for entry in humanOnly {
            guard !hasQuery || Self.matches(needle, entry.title, entry.id, entry.page) else { continue }
            result.readings.append(
                AgentSettingReading(
                    id: entry.id, page: entry.page, title: entry.title, value: entry.value, safetyTier: .humanOnly,
                    note: "Must be changed directly in Settings"))
            if hasQuery {
                result.humanCards.append(
                    AgentHumanActionCard(
                        title: "Open \(entry.page) Settings",
                        reason: "\(entry.title) affects security or defaults and can only be changed directly by you.",
                        destination: entry.dest, buttonLabel: "Open \(entry.page)"))
            }
        }

        // Any wording that names MCP finds it, such as "external MCP servers".
        if !hasQuery || needle.contains("mcp") || Self.matches(needle, "External MCP Servers", "mcpServers", "Agents") {
            result.readings.append(
                AgentSettingReading(
                    id: "mcpServers", page: "Agents", title: "External MCP Servers", value: mcpServersSummary(),
                    safetyTier: .humanOnly, note: Self.mcpServersPlace))
            if hasQuery {
                result.humanCards.append(
                    AgentHumanActionCard(
                        title: "Open Agents Settings", reason: Self.mcpServersPlace, destination: "aiAndMemory",
                        buttonLabel: "Open Agents"))
            }
        }

        let customizedCount = Self.safeSettings.filter { $0.read(prefs) != $0.defaultValue }.count
        result.findings.append(
            finding(
                "Settings", .info,
                "\(customizedCount) customized \(customizedCount == 1 ? "preference" : "preferences")",
                "\(result.readings.count) \(result.readings.count == 1 ? "setting" : "settings") inspected. Security and permission settings stay read-only to Ask."
            ))
        return result
    }

    /// How many MCP servers the person gave Ohm. Never what they are, since their commands and headers may hold tokens.
    private func mcpServersSummary() -> String {
        guard let servers = try? OhmMCPServerStore.ohm.load() else { return "Unknown, their file can't be read" }
        return "\(servers.count) configured, \(OhmMCPServerStore.ohm.enabledServers().count) enabled"
    }

    private func inspectHarnesses() async -> ProbeResult {
        let tool = ohmToolPath
        let (report, symlinkStatus, skills) = await Task.detached(priority: .userInitiated) {
            let setup = ExternalAgentSetup()
            return (
                HarnessDiscovery.scan(checkAuth: true),
                setup.cliSymlinkStatus(expectedTarget: tool),
                ExternalAgentSetup.skillsStatus()
            )
        }.value

        var result = ProbeResult()
        let ready = report.harnesses.filter { $0.authStatus == .authenticated || $0.authStatus == .unknown }
        let unauthed = report.harnesses.filter { $0.authStatus == .unauthenticated }
        let authEvidence = report.harnesses.map { "\($0.displayName): \($0.authStatus.rawValue)" }

        if ready.isEmpty {
            result.findings.append(
                finding(
                    "AI & Harnesses", .issue,
                    report.harnesses.isEmpty ? "No AI coding harnesses found" : "AI harnesses need sign-in",
                    report.harnesses.isEmpty
                        ? "Install Claude Code or Codex so Ask can run on this Mac."
                        : "Found \(unauthed.map(\.displayName).joined(separator: ", ")), but none are signed in.",
                    evidence: authEvidence))
            result.humanCards.append(
                AgentHumanActionCard(
                    title: "Configure AI Providers",
                    reason: "Sign in to Claude Code or Codex in Terminal, then re-check Ask readiness.",
                    destination: "aiAndMemory", buttonLabel: "Open Agents"))
        } else {
            let suffix =
                unauthed.isEmpty ? "" : " Needs sign-in: \(unauthed.map(\.displayName).joined(separator: ", "))."
            result.findings.append(
                finding(
                    "AI & Harnesses", .healthy,
                    "\(ready.count) AI \(ready.count == 1 ? "harness" : "harnesses") ready",
                    "Ready: \(ready.map(\.displayName).joined(separator: ", ")).\(suffix)",
                    evidence: authEvidence))
        }

        result.findings.append(
            finding("MCP Servers", .info, "External MCP servers: \(mcpServersSummary())", Self.mcpServersPlace))

        switch symlinkStatus {
        case .linked:
            result.findings.append(
                finding("Command Line", .healthy, "ohm CLI linked", "~/.local/bin/ohm points to this copy of Ohm."))
        case .missing, .linkedElsewhere:
            let detail =
                if case .linkedElsewhere(let other) = symlinkStatus {
                    "~/.local/bin/ohm currently points to \(other)."
                } else {
                    "~/.local/bin/ohm is not installed."
                }
            result.findings.append(finding("Command Line", .warning, "ohm CLI link needs update", detail))
            result.proposals.append(
                proposal(
                    .cliRepairSymlink, title: "Install / Repair ~/.local/bin/ohm Link",
                    summary:
                        "Links ~/.local/bin/ohm to this Ohm app bundle so Terminal and external agents can reach Ohm.",
                    scope: "This Mac", before: symlinkStatus == .missing ? "Missing" : "Linked elsewhere",
                    after: "Linked to current Ohm", undoable: false))
        case .foreign(let path):
            result.findings.append(
                finding(
                    "Command Line", .warning, "~/.local/bin/ohm points to another tool",
                    "Left untouched because it points to \(path)."))
        case .occupied:
            result.findings.append(
                finding(
                    "Command Line", .warning, "~/.local/bin/ohm is occupied by another file",
                    "Ohm did not overwrite an unrelated file at ~/.local/bin/ohm."))
        }

        let staleSkills = skills.filter { $0.state == .stale }
        if !staleSkills.isEmpty {
            let names = staleSkills.map(\.agentName).joined(separator: ", ")
            result.findings.append(
                finding(
                    "Command Line", .warning, "\(staleSkills.count) agent skill(s) out of date",
                    "Update available for: \(names)."))
            result.proposals.append(
                proposal(
                    .cliUpdateSkills, title: "Update Managed Ohm Agent Skills",
                    summary: "Refreshes Ohm's skill files for \(names).", scope: "This Mac",
                    before: "\(staleSkills.count) stale", after: "Up to date", undoable: false))
        }

        if let failure = application.ohm.commandLineFailure {
            let clean = OhmDiagnosticJournal.sanitize(failure)
            result.findings.append(finding("Command Line", .issue, "Command line bridge error", clean))
            result.humanCards.append(
                AgentHumanActionCard(
                    title: "Check Command Line Access", reason: clean, destination: "advanced",
                    buttonLabel: "Open Advanced"))
        } else if UserDefaults.standard.bool(forKey: OhmMacExternalAgentHost.enabledKey) {
            result.findings.append(
                finding(
                    "Command Line", .healthy, "Command line access enabled",
                    "External coding agents can connect to Ohm."))
        } else {
            result.findings.append(
                finding(
                    "Command Line", .info, "Command line access is off",
                    "Turn it on in Settings -> Advanced -> Command Line if you want external tools to drive Ohm."))
        }

        if let lastAsk = OhmDiagnosticJournal.shared.lastAskFailure() {
            result.findings.append(
                finding("Ask", .warning, "Recent Ask error (\(lastAsk.category))", lastAsk.summary))
        }
        return result
    }

    private func inspectPermissions() async -> ProbeResult {
        var result = ProbeResult()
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
            let list = missing.joined(separator: ", ")
            result.findings.append(
                finding(
                    "Permissions", .warning, "Computer Use missing macOS permission(s)",
                    "Computer Use is on, but macOS has not granted: \(list)."))
            result.humanCards.append(
                AgentHumanActionCard(
                    title: "Grant macOS Permissions",
                    reason:
                        "Allow \(missing.joined(separator: " and ")) in Settings -> Advanced -> Command Line so Computer Use can control Mac apps.",
                    destination: "advanced", buttonLabel: "Open Advanced"))
        } else {
            result.findings.append(
                finding(
                    "Permissions", .healthy, "macOS Automation Permissions",
                    "Computer Use: \(OhmMacComputer.isEnabled ? "On" : "Off"), Accessibility: \(axTrusted ? "Allowed" : "Not granted"), Screen Recording: \(screenCapture ? "Allowed" : "Not granted")."
                ))
        }

        let passkeyStatus = application.passkeyAccess.status
        let passkeySeverity: AgentDiagnosticFinding.Severity =
            passkeyStatus.isReady ? .healthy : (passkeyStatus.needsAttention ? .warning : .info)
        result.findings.append(
            finding(
                "Passwords", passkeySeverity, String(localized: passkeyStatus.title),
                String(localized: passkeyStatus.detail)))
        if !passkeyStatus.isReady && passkeyStatus.needsAttention {
            result.humanCards.append(
                AgentHumanActionCard(
                    title: "Enable Passkeys & Passwords", reason: String(localized: passkeyStatus.detail),
                    destination: "passwords", buttonLabel: "Open Passwords"))
        }
        result.findings.append(
            finding(
                "Permissions", .info, "System browser permissions",
                "Passkeys: \(passkeyStatus.name), Notifications: \(notifications.isAllowed ? "Allowed" : "Not allowed"), Location: \(location.isAllowed ? "Allowed" : "Not allowed")."
            ))
        return result
    }

    private func inspectSyncAndDevices() -> ProbeResult {
        var result = ProbeResult()
        let syncStatus = application.cloudSync.status
        let hasError = syncStatus.problem != nil || syncStatus.failureMessage != nil
        let phase = String(localized: syncStatus.phase.title)
        let account = String(localized: syncStatus.account.title)

        if syncStatus.conflict != nil {
            result.findings.append(
                finding(
                    "iCloud Sync", .issue, "iCloud Sync has a conflict to resolve",
                    "iCloud has \(syncStatus.observedCloudRecords.map(String.init) ?? "unknown") record(s). Choose which copy to keep in Settings -> Health.",
                    evidence: ["Phase: \(phase)"]))
            result.humanCards.append(
                AgentHumanActionCard(
                    title: "Resolve iCloud Sync Conflict",
                    reason: "Only you can choose whether to keep This Mac or iCloud data.", destination: "health",
                    buttonLabel: "Open Health & Sync"))
        } else if hasError {
            result.findings.append(
                finding(
                    "iCloud Sync", .warning, "iCloud Sync reported an error",
                    "Account: \(account), status: \(phase).", evidence: [syncStatus.failureMessage ?? phase]))
            if syncStatus.isEnabled {
                result.proposals.append(
                    proposal(
                        .syncRetry, title: "Retry iCloud Sync Now",
                        summary: "Triggers an immediate sync attempt without overwriting local or iCloud data.",
                        scope: "iCloud Sync", before: phase, after: "Sync requested", undoable: false))
            }
        } else {
            result.findings.append(
                finding(
                    "iCloud Sync", syncStatus.isEnabled ? .healthy : .info,
                    syncStatus.isEnabled ? "iCloud Sync healthy" : "iCloud Sync is off",
                    "Account: \(account), status: \(phase)."))
        }

        if let link = application.ohm.intelligence?.deviceLink {
            result.findings.append(
                finding(
                    "Device Link", .info, "Device Link status",
                    "Hosting: \(link.isHosting ? "On" : "Off"), paired devices: \(link.paired.count)."))
        }
        return result
    }

    private func inspectExtensions(space: SpaceModel?) -> ProbeResult {
        guard let space else { return ProbeResult() }
        let installed = core.state.installedExtensions[space.profileID] ?? []
        guard !installed.isEmpty else {
            return ProbeResult(findings: [
                finding(
                    "Extensions", .info, "No Chromium extensions installed in \(space.settings.name)",
                    "Extensions are not affecting this Space.")
            ])
        }

        var result = ProbeResult()
        let enabled = installed.filter(\.enabled)
        result.findings.append(
            finding(
                "Extensions", .info, "\(enabled.count) of \(installed.count) extension(s) enabled",
                enabled.map(\.name).joined(separator: ", "),
                evidence: installed.map { "\($0.name) (\($0.version)): \($0.enabled ? "enabled" : "disabled")" }))
        for ext in installed where ext.changeable {
            let kind: OhmRepairActionKind = ext.enabled ? .extensionDisable : .extensionEnable
            result.proposals.append(
                proposal(
                    kind, title: "\(ext.enabled ? "Disable" : "Re-enable") Extension '\(ext.name)'",
                    summary: ext.enabled
                        ? "Temporarily disables '\(ext.name)' in \(space.settings.name) to test if it is breaking the page."
                        : "Turns '\(ext.name)' back on in \(space.settings.name).",
                    scope: "Space '\(space.settings.name)'", spaceID: space.id,
                    before: ext.enabled ? "Enabled" : "Disabled", after: ext.enabled ? "Disabled" : "Enabled",
                    parameters: ["extensionID": ext.id, "extensionName": ext.name]))
        }
        return result
    }

    // MARK: - Actions - Repair & Undo Implementations

    private func applySiteBlocking(_ proposal: AgentRepairProposal, blocks: Bool) throws -> AgentRepairOutcome {
        guard let spaceID = proposal.spaceID, let host = proposal.host,
            let origin = origin(from: proposal, host: host)
        else {
            throw BrowserBridgeError.unsupportedAction("Missing site origin for ad-blocking change.")
        }
        let before = (try? core.query(ContentBlockingApplies(spaceID: spaceID, origin: origin))) ?? !blocks
        _ = try core.send(SetSiteContentBlocking(spaceID: spaceID, origin: origin, blocks: blocks))
        reloadTab(proposal.tabID)
        let after = (try? core.query(ContentBlockingApplies(spaceID: spaceID, origin: origin))) ?? blocks
        let verified = after == blocks
        return outcome(
            proposal, ok: verified, verified: verified,
            before: before ? "Blocking On" : "Site Exempt", after: after ? "Blocking On" : "Site Exempt",
            detail: verified
                ? "Ad blocking for \(host) is now \(after ? "On" : "Off (exempt)") and the tab is reloading."
                : "Ad blocking state did not match expected value after update.",
            undo: UndoPayload(
                actionKind: proposal.actionKind.rawValue, tabID: proposal.tabID, spaceID: spaceID, host: host,
                originScheme: origin.scheme, originPort: origin.port, previousBool: before))
    }

    private func undoSiteBlocking(_ record: OhmRepairRecord, _ payload: UndoPayload) throws -> AgentRepairOutcome {
        guard let spaceID = payload.spaceID, let host = payload.host, let previous = payload.previousBool,
            let origin = origin(from: payload, host: host)
        else {
            throw BrowserBridgeError.unsupportedAction("Missing site blocking undo target.")
        }
        _ = try core.send(SetSiteContentBlocking(spaceID: spaceID, origin: origin, blocks: previous))
        reloadTab(payload.tabID)
        return reverted(record, detail: "Restored ad blocking for \(host) to \(previous ? "On" : "Off").")
    }

    private func applyUnhideElements(_ proposal: AgentRepairProposal) throws -> AgentRepairOutcome {
        guard let pageURL = proposal.parameters["pageURL"], !pageURL.isEmpty else {
            throw BrowserBridgeError.unsupportedAction("Missing pageURL for unhide elements.")
        }
        _ = try core.send(UnblockElements(pageURL: pageURL))
        reloadTab(proposal.tabID)
        return outcome(
            proposal, after: "Cleared",
            detail: "Cleared custom element-picker hide rules for \(proposal.host ?? "this site") and reloaded.")
    }

    private func applySwitchEngine(_ proposal: AgentRepairProposal) async throws -> AgentRepairOutcome {
        guard let tabID = proposal.tabID, let target = resolveTargetTab(tabID: tabID), let page = target.page else {
            throw BrowserBridgeError.unsupportedAction("The target tab is no longer open.")
        }
        let before = page.corePage.state?.engine ?? defaultEngine()
        let wanted: EngineKind = proposal.parameters["engine"] == "chromium" ? .chromium : .webKit
        _ = page.corePage.move(to: wanted)
        try? await Task.sleep(for: .milliseconds(350))
        let after = application.pages.residentPage(ofTab: tabID)?.corePage.state?.engine ?? wanted
        let verified = after == wanted
        return outcome(
            proposal, ok: verified, verified: verified, before: Self.engineLabel(before),
            after: Self.engineLabel(after),
            detail: verified
                ? "Moved this tab to \(Self.engineLabel(after))." : "Tab engine did not change as requested.",
            undo: UndoPayload(
                actionKind: proposal.actionKind.rawValue, tabID: tabID, spaceID: target.space.id, host: proposal.host,
                previousEngine: Self.engineName(before)))
    }

    private func undoSwitchEngine(_ record: OhmRepairRecord, _ payload: UndoPayload) throws -> AgentRepairOutcome {
        guard let tabID = payload.tabID, let prev = payload.previousEngine, let target = resolveTargetTab(tabID: tabID)
        else {
            throw BrowserBridgeError.unsupportedAction("The tab is no longer open.")
        }
        _ = target.page?.corePage.move(to: prev == "chromium" ? .chromium : .webKit)
        return reverted(record, detail: "Switched tab back to \(prev).")
    }

    private func applyRememberEngine(_ proposal: AgentRepairProposal) throws -> AgentRepairOutcome {
        guard let spaceID = proposal.spaceID, let host = proposal.host, let origin = origin(from: proposal, host: host)
        else {
            throw BrowserBridgeError.unsupportedAction("Missing site origin for engine rule.")
        }
        let kind: EngineKind = proposal.parameters["engine"] == "chromium" ? .chromium : .webKit
        _ = try core.send(ChooseSiteEngine(spaceID: spaceID, origin: origin, engine: kind))
        return outcome(
            proposal, detail: "Saved per-site engine rule for \(host).",
            undo: UndoPayload(
                actionKind: proposal.actionKind.rawValue, tabID: proposal.tabID, spaceID: spaceID, host: host,
                originScheme: origin.scheme, originPort: origin.port))
    }

    private func undoRememberEngine(_ record: OhmRepairRecord, _ payload: UndoPayload) throws -> AgentRepairOutcome {
        guard let host = payload.host, let origin = origin(from: payload, host: host) else {
            throw BrowserBridgeError.unsupportedAction("Missing site origin for engine rule undo.")
        }
        _ = try core.send(ForgetEngineRule(origin: origin))
        return reverted(record, after: "Default engine", detail: "Removed remembered engine rule for \(host).")
    }

    private func applyForgetEngine(_ proposal: AgentRepairProposal) throws -> AgentRepairOutcome {
        guard let host = proposal.host, let origin = origin(from: proposal, host: host) else {
            throw BrowserBridgeError.unsupportedAction("Missing site origin for forgetting engine rule.")
        }
        _ = try core.send(ForgetEngineRule(origin: origin))
        return outcome(
            proposal, after: "Default engine", detail: "Removed remembered engine override for \(host).",
            undo: UndoPayload(
                actionKind: proposal.actionKind.rawValue, tabID: proposal.tabID, spaceID: proposal.spaceID, host: host,
                originScheme: origin.scheme, originPort: origin.port, previousEngine: proposal.parameters["engine"]))
    }

    private func undoForgetEngine(_ record: OhmRepairRecord, _ payload: UndoPayload) throws -> AgentRepairOutcome {
        guard let spaceID = payload.spaceID, let host = payload.host, let prev = payload.previousEngine,
            let origin = origin(from: payload, host: host)
        else {
            throw BrowserBridgeError.unsupportedAction("Missing engine rule undo details.")
        }
        _ = try core.send(
            ChooseSiteEngine(spaceID: spaceID, origin: origin, engine: prev == "chromium" ? .chromium : .webKit))
        return reverted(record, after: prev, detail: "Restored remembered engine rule (\(prev)) for \(host).")
    }

    private func applyReloadAndRetest(_ proposal: AgentRepairProposal) async throws -> AgentRepairOutcome {
        guard let tabID = proposal.tabID, let target = resolveTargetTab(tabID: tabID), let page = target.page else {
            throw BrowserBridgeError.unsupportedAction("The target tab is no longer open.")
        }
        _ = page.enginePage.observeActivity(true)
        page.performReload(.standard)
        try? await Task.sleep(for: .seconds(2))
        let failure = application.pages.residentPage(ofTab: tabID)?.webContentFailureMessage
        let clean = OhmDiagnosticJournal.sanitize(failure ?? "")
        let verified = failure?.isEmpty != false
        return outcome(
            proposal, verified: verified,
            after: verified ? "Loaded without page error" : "Error: \(clean)",
            detail: verified
                ? "Reloaded and confirmed no page load error." : "Page still failed after reload: \(clean).")
    }

    private func applyClearSiteCache(_ proposal: AgentRepairProposal) async throws -> AgentRepairOutcome {
        guard let host = proposal.host,
            let space = unlockedSpaces().first(where: { $0.id == proposal.spaceID }) ?? unlockedSpaces().first
        else {
            throw BrowserBridgeError.unsupportedAction("Missing host or unlocked Space for cache clearing.")
        }
        let ok = await core.deleteData(
            DeleteSiteData(
                requestID: UUID(), profileID: space.profileID, ephemeral: false, hosts: [host], categories: [.cache]))
        reloadTab(proposal.tabID)
        return outcome(
            proposal, ok: ok, verified: ok, before: "Cached assets",
            after: ok ? "Cache cleared (cookies preserved)" : "Failed",
            detail: ok
                ? "Cleared cached files for \(host) without touching cookies or sign-in sessions, then reloaded."
                : "Cache deletion did not finish cleanly.")
    }

    private func applyResetSitePermission(_ proposal: AgentRepairProposal) throws -> AgentRepairOutcome {
        guard let rawID = proposal.parameters["recordID"], let recordID = UUID(uuidString: rawID) else {
            throw BrowserBridgeError.unsupportedAction("Missing permission record ID.")
        }
        _ = try core.send(ResetSitePermission(recordID: recordID))
        return outcome(proposal, after: "Ask", detail: "Reset saved site permission back to Ask.")
    }

    private func applyRefreshFilterLists(_ proposal: AgentRepairProposal) throws -> AgentRepairOutcome {
        _ = try core.send(RefreshFilterLists())
        return outcome(
            proposal, after: "Refreshing filter lists",
            detail: "Requested fresh downloads for enabled ad-block filter lists.")
    }

    private func applySafeSetting(_ proposal: AgentRepairProposal) throws -> AgentRepairOutcome {
        guard let settingID = proposal.parameters["settingID"],
            let descriptor = Self.safeSettings.first(where: { $0.id == settingID }),
            let workspaceID = primaryWorkspaceID()
        else {
            throw BrowserBridgeError.unsupportedAction(
                "Setting '\(proposal.parameters["settingID"] ?? "")' is not in the safe repair allowlist.")
        }
        let prefs = core.state.workspaces[workspaceID]?.appPreferences ?? .default
        let before = descriptor.read(prefs)
        let target =
            proposal.actionKind == .settingReset ? descriptor.defaultValue : proposal.parameters["value"] == "true"
        _ = try core.send(SetAppPreferenceSwitch(workspaceID: workspaceID, choice: descriptor.choice, isOn: target))
        let after = descriptor.read(core.state.workspaces[workspaceID]?.appPreferences ?? prefs)
        let verified = after == target
        return outcome(
            proposal, ok: verified, verified: verified, before: before ? "On" : "Off", after: after ? "On" : "Off",
            detail: verified
                ? "Updated '\(descriptor.title)' from \(before ? "On" : "Off") to \(after ? "On" : "Off")."
                : "Setting value did not match expected state after update.",
            undo: UndoPayload(actionKind: proposal.actionKind.rawValue, previousBool: before, settingID: settingID))
    }

    private func undoSafeSetting(_ record: OhmRepairRecord, _ payload: UndoPayload) throws -> AgentRepairOutcome {
        guard let settingID = payload.settingID, let prev = payload.previousBool,
            let descriptor = Self.safeSettings.first(where: { $0.id == settingID }),
            let workspaceID = primaryWorkspaceID()
        else {
            throw BrowserBridgeError.unsupportedAction("Missing setting undo details.")
        }
        _ = try core.send(SetAppPreferenceSwitch(workspaceID: workspaceID, choice: descriptor.choice, isOn: prev))
        let label = prev ? "On" : "Off"
        return reverted(
            record, summary: "Reverted \(descriptor.title)", after: label,
            detail: "Restored '\(descriptor.title)' to \(label).")
    }

    private func applyExtension(_ proposal: AgentRepairProposal, enable: Bool) throws -> AgentRepairOutcome {
        guard let spaceID = proposal.spaceID, let extensionID = proposal.parameters["extensionID"] else {
            throw BrowserBridgeError.unsupportedAction("Missing extension target.")
        }
        _ = try core.send(
            ChangeExtension(spaceID: spaceID, extensionID: extensionID, change: enable ? .enable : .disable))
        return outcome(
            proposal, before: enable ? "Disabled" : "Enabled", after: enable ? "Enabled" : "Disabled",
            detail:
                "\(enable ? "Enabled" : "Disabled") extension '\(proposal.parameters["extensionName"] ?? extensionID)'.",
            undo: UndoPayload(
                actionKind: proposal.actionKind.rawValue, tabID: proposal.tabID, spaceID: spaceID, host: proposal.host,
                previousBool: !enable, extensionID: extensionID))
    }

    private func undoExtension(_ record: OhmRepairRecord, _ payload: UndoPayload) throws -> AgentRepairOutcome {
        guard let spaceID = payload.spaceID, let extensionID = payload.extensionID, let prev = payload.previousBool
        else {
            throw BrowserBridgeError.unsupportedAction("Missing extension undo details.")
        }
        _ = try core.send(
            ChangeExtension(spaceID: spaceID, extensionID: extensionID, change: prev ? .enable : .disable))
        let label = prev ? "Enabled" : "Disabled"
        return reverted(record, after: label, detail: "Restored extension state to \(label).")
    }

    private func applySyncRetry(_ proposal: AgentRepairProposal) async -> AgentRepairOutcome {
        await application.cloudSync.refresh()
        let syncStatus = application.cloudSync.status
        let hasError = syncStatus.problem != nil || syncStatus.failureMessage != nil
        let phase = String(localized: syncStatus.phase.title)
        return outcome(
            proposal, ok: !hasError, verified: !hasError, after: phase,
            detail: hasError
                ? "Sync still reports an error. Open Settings -> Health to review diagnostics."
                : "Triggered iCloud sync; status is now \(phase).")
    }

    private func applyRepairSymlink(_ proposal: AgentRepairProposal) throws -> AgentRepairOutcome {
        let setup = ExternalAgentSetup()
        try setup.installCLISymlink(from: ohmToolPath)
        let verified = setup.cliSymlinkStatus(expectedTarget: ohmToolPath) == .linked
        return outcome(
            proposal, ok: verified, verified: verified,
            after: verified ? "Linked at ~/.local/bin/ohm" : "Not linked",
            detail: verified
                ? "Verified ~/.local/bin/ohm points to this copy of Ohm."
                : "Symlink could not be verified after installation.")
    }

    private func applyUpdateSkills(_ proposal: AgentRepairProposal) async throws -> AgentRepairOutcome {
        let statuses = try await Task.detached(priority: .userInitiated) {
            try ExternalAgentSetup.installSkillsAuto()
        }.value
        let installed = statuses.filter { $0.state == .installed }.count
        return outcome(
            proposal, after: "\(installed) agent target(s) updated",
            detail: "Updated managed Ohm skills for \(installed) local coding agent(s).")
    }

    private func applyBugReportDraft(_ proposal: AgentRepairProposal) -> AgentRepairOutcome {
        let draft = buildBugReportDraft(
            symptom: proposal.parameters["symptom"] ?? proposal.summary,
            activeHost: proposal.host, activeEngine: proposal.parameters["engine"])
        return outcome(
            proposal, scope: "Local draft only", before: "No report", after: "Draft ready",
            detail: "Generated a redacted local bug report and prefilled GitHub issue URL. Nothing was uploaded.",
            bugReport: draft)
    }

    // MARK: - Actions - Helpers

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
        let space: SpaceModel?
        let tab: TabStateModel?
        if let tabID {
            let match = spaces.lazy.compactMap { s -> (SpaceModel, TabStateModel)? in
                guard let tab = s.tabs.model(tabID), tab.nativeView == nil else { return nil }
                return (s, tab)
            }.first
            (space, tab) = (match?.0, match?.1)
        } else if let shown = browser.shownSpace, let s = spaces.first(where: { $0.id == shown.id }),
            let selectedID = browser.selectedTabID(in: s.id), let t = s.tabs.model(selectedID), t.nativeView == nil
        {
            (space, tab) = (s, t)
        } else {
            (space, tab) = (nil, nil)
        }
        guard let space, let tab else { return nil }
        let page = application.pages.residentPage(ofTab: tab.id)
        let url =
            page?.live.displayURL ?? page?.live.url.flatMap(URL.init(string:)) ?? tab.url.flatMap(URL.init(string:))
        return ResolvedTarget(space: space, tab: tab, page: page, url: url)
    }

    private func reloadTab(_ tabID: UUID?) {
        if let tabID { resolveTargetTab(tabID: tabID)?.page?.performReload(.standard) }
    }

    private func explainBlockedRequest(
        spaceID: UUID, url: String, source: String, resourceType: String?
    ) -> AgentAdBlockExplanation? {
        let kind =
            BlockedRequestKind.all.first(where: { $0.name == (resourceType ?? "document").lowercased() }) ?? .document
        guard
            let explained = try? core.query(
                ExplainBlockedRequest(spaceID: spaceID, url: url, sourceURL: source, resourceKind: kind))
        else { return nil }
        return AgentAdBlockExplanation(
            url: OhmDiagnosticJournal.sanitize(url), sourceURL: OhmDiagnosticJournal.sanitize(source),
            resourceType: kind.name, isBlockingEnabled: explained.isBlockingEnabled,
            isSiteExempt: explained.isSiteExempt, shouldBlock: explained.shouldBlock, verdict: explained.verdict,
            matchedFilter: explained.matchedFilter, exceptionFilter: explained.exceptionFilter,
            matchedListName: explained.matchedListName, isImportant: explained.isImportant,
            isRedirect: explained.isRedirect, filterCompiling: explained.filterCompiling,
            failingLists: explained.failingLists)
    }

    private func defaultEngine() -> EngineKind {
        core.state.engines?.engines.first(where: \.isDefault)?.kind ?? .webKit
    }

    private func makeOrigin(from url: URL) -> SiteOrigin? {
        guard let scheme = url.scheme?.lowercased(), let host = url.host?.lowercased(), !host.isEmpty else {
            return nil
        }
        return SiteOrigin(scheme: scheme, host: host, port: url.port ?? (scheme == "http" ? 80 : 443))
    }

    private func origin(from proposal: AgentRepairProposal, host: String) -> SiteOrigin? {
        makeOrigin(
            scheme: proposal.parameters["scheme"] ?? "https", host: host,
            port: Int(proposal.parameters["port"] ?? "443") ?? 443)
    }

    private func origin(from payload: UndoPayload, host: String) -> SiteOrigin? {
        makeOrigin(scheme: payload.originScheme ?? "https", host: host, port: payload.originPort ?? 443)
    }

    private func makeOrigin(scheme: String, host: String, port: Int) -> SiteOrigin? {
        let cleanHost = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return cleanHost.isEmpty ? nil : SiteOrigin(scheme: scheme.lowercased(), host: cleanHost, port: port)
    }

    private func finding(
        _ subsystem: String, _ severity: AgentDiagnosticFinding.Severity, _ title: String, _ detail: String,
        evidence: [String] = []
    ) -> AgentDiagnosticFinding {
        AgentDiagnosticFinding(
            subsystem: subsystem, severity: severity, title: title, detail: detail, evidence: evidence)
    }

    private func proposal(
        _ kind: OhmRepairActionKind, title: String, summary: String, scope: String, host: String? = nil,
        target: ResolvedTarget? = nil, spaceID: UUID? = nil, before: String, after: String, undoable: Bool = true,
        parameters: [String: String] = [:]
    ) -> AgentRepairProposal {
        AgentRepairProposal(
            actionKind: kind, tier: .confirmable, title: title, summary: summary, scope: scope, host: host,
            tabID: target?.tab.id, spaceID: spaceID ?? target?.space.id, beforeValue: before, afterValue: after,
            isUndoable: undoable, parameters: parameters)
    }

    private func outcome(
        _ proposal: AgentRepairProposal, ok: Bool = true, verified: Bool = true, scope: String? = nil,
        before: String? = nil, after: String? = nil, detail: String, undo: UndoPayload? = nil,
        bugReport: OhmBugReportBuilder.Draft? = nil
    ) -> AgentRepairOutcome {
        let undoJSON = undo.flatMap { payload in
            (try? JSONEncoder().encode(payload)).flatMap { String(data: $0, encoding: .utf8) }
        }
        return AgentRepairOutcome(
            ok: ok, actionKind: proposal.actionKind.rawValue, summary: proposal.title, scope: scope ?? proposal.scope,
            beforeValue: before ?? proposal.beforeValue, afterValue: after ?? proposal.afterValue, verified: verified,
            verificationDetail: detail, isUndoable: undoJSON != nil, undoPayloadJSON: undoJSON, bugReport: bugReport)
    }

    private func reverted(
        _ record: OhmRepairRecord, summary: String? = nil, after: String? = nil, detail: String
    ) -> AgentRepairOutcome {
        AgentRepairOutcome(
            ok: true, actionKind: "undo", summary: summary ?? "Reverted \(record.summary)", scope: record.scope,
            beforeValue: record.afterValue, afterValue: after ?? record.beforeValue, verified: true,
            verificationDetail: detail, isUndoable: false)
    }

    private static func engineLabel(_ kind: EngineKind) -> String {
        kind == .chromium ? "Chromium (Compatibility)" : "WebKit"
    }

    private static func engineName(_ kind: EngineKind) -> String {
        kind == .chromium ? "chromium" : "webkit"
    }

    private static func matches(_ needle: String, _ values: String...) -> Bool {
        values.contains { $0.lowercased().contains(needle) }
    }

    private static func summarize(_ findings: [AgentDiagnosticFinding]) -> String {
        let issues = findings.filter { $0.severity == .issue }.count
        let warnings = findings.filter { $0.severity == .warning }.count
        if issues > 0 {
            let issueText = "\(issues) \(issues == 1 ? "issue" : "issues")"
            return warnings > 0
                ? "\(issueText) and \(warnings) \(warnings == 1 ? "warning" : "warnings") found."
                : "\(issueText) found."
        }
        if warnings > 0 { return "\(warnings) \(warnings == 1 ? "warning" : "warnings"), no critical issues." }
        return "Everything checked looks healthy."
    }

    private static func deduplicatedCards(_ cards: [AgentHumanActionCard]) -> [AgentHumanActionCard] {
        var seen: Set<String> = []
        return cards.filter { seen.insert("\($0.destination)|\($0.title)").inserted }
    }
}
