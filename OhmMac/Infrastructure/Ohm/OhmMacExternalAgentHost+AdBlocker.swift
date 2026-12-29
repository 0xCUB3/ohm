import Foundation
import OhmAgentRuntime

/// Shared Ad Blocker control for both the `ohm adblock` CLI and the `browser_adblock` agent tool.
extension OhmOhmBrowserBridge {
    // MARK: - Types

    private struct AdBlockerRefusal: Error {
        let message: String

        init(_ message: String) { self.message = message }
    }

    // MARK: - Actions

    func controlAdBlocker(action: String, values: [String]) async throws -> String {
        OhmJSON.string(await Self.applyAdBlocker(verb: action, words: values, text: nil, in: application))
    }

    static func applyAdBlocker(
        verb: String, words: [String], text: String?, in application: BrowserMacApplication
    ) async -> [String: Any] {
        do {
            try await changeAdBlocker(verb, words, text: text, in: application)
        } catch {
            let message =
                (error as? AdBlockerRefusal)?.message ?? (error as? OhmKernel.FilterListFailure)?.message
                ?? (error as? Rejection)?.explanation ?? error.localizedDescription
            return ["ok": false, "error": message]
        }
        return adBlockerStatus(in: application)
    }

    private static func changeAdBlocker(
        _ verb: String, _ words: [String], text: String?, in application: BrowserMacApplication
    ) async throws {
        let core = application.browser.core
        switch verb {
        case "status": break
        case "on", "off": _ = try core.send(SetContentBlocking(isOn: verb == "on"))
        case "add":
            if let text {
                try core.addFilterList(text, named: words.first ?? String(localized: "Pasted List"))
            } else {
                for address in words { try core.addFilterList(at: address) }
            }
            await application.filterLists.check()
        case "enable", "disable":
            for entry in try words.map({ try filterList($0, in: application) }) {
                entry.setOn(verb == "enable", in: core)
            }
            await application.filterLists.check()
        case "remove":
            for entry in try words.map({ try filterList($0, in: application) }) {
                guard entry.added != nil else {
                    throw AdBlockerRefusal("“\(entry.title)” comes with Ohm, so it can only be disabled.")
                }
                _ = try core.send(RemoveCustomFilterList(id: entry.id))
            }
        case "update":
            guard application.filterLists.isOnline else { throw AdBlockerRefusal("This Mac is offline.") }
            _ = try core.send(RefreshFilterLists())
            await application.filterLists.check()
        case "rule":
            let own = core.state.filterLists.customFilters
            let lines = Set(own.split(whereSeparator: \.isNewline).map(String.init))
            let new = words.filter { !lines.contains($0) }.joined(separator: "\n")
            if let problem = try core.query(CheckFilters(text: new)).first {
                throw AdBlockerRefusal(
                    "\(String(localized: problem.kind.text)) \(new.split(separator: "\n")[problem.line - 1])")
            }
            guard !new.isEmpty else { return }
            _ = try core.send(SetCustomFilters(text: own.isEmpty || own.hasSuffix("\n") ? own + new : own + "\n" + new))
        case "remove_rule":
            let targets = Set(words)
            let kept = core.state.filterLists.customFilters
                .split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
                .map(String.init)
                .filter { !targets.contains($0.trimmingCharacters(in: .whitespaces)) }
            _ = try core.send(SetCustomFilters(text: kept.joined(separator: "\n")))
        case "pause", "resume":
            for site in words {
                guard let origin = SiteOrigin(domainInput: site) else {
                    throw AdBlockerRefusal("“\(site)” isn’t a website.")
                }
                try setBlocking(verb == "resume", on: origin, in: application)
            }
        default: throw AdBlockerRefusal("Unknown command “\(verb)”.")
        }
    }

    /// Pauses the Space on screen, as its settings do, and resumes every Space the site is paused in.
    private static func setBlocking(
        _ blocks: Bool, on origin: SiteOrigin, in application: BrowserMacApplication
    ) throws {
        let browser = application.browser
        let spaceIDs =
            blocks
            ? pausedSites(in: application).filter { $0.origin == origin }.map(\.spaceID)
            : [browser.spaceModel(browser.selectedSpaceID)].compactMap(\.self)
                .filter { !application.spaceAccess.isLocked($0) }.map(\.id)
        guard blocks || !spaceIDs.isEmpty else { throw AdBlockerRefusal("Unlock this Space first.") }
        for id in spaceIDs {
            _ = try browser.core.send(SetSiteContentBlocking(spaceID: id, origin: origin, blocks: blocks))
        }
    }

    private static func filterLists(in application: BrowserMacApplication) -> [OrbitFilterListEntry] {
        OrbitFilterListEntry.grouped(application.browser.core.state.filterLists, matching: "").flatMap(\.lists)
    }

    private static func pausedSites(in application: BrowserMacApplication) -> [SiteContentBlocking] {
        OrbitAdBlockerSettingsPane.pausedSites(of: application.browser, access: application.spaceAccess)
    }

    /// The one list called `name`, or whose address or ID it is.
    private static func filterList(_ name: String, in application: BrowserMacApplication) throws -> OrbitFilterListEntry
    {
        let lists = filterLists(in: application)
        if let exact = lists.first(where: {
            $0.title.localizedCaseInsensitiveCompare(name) == .orderedSame || $0.added?.url == name
                || $0.id.uuidString.caseInsensitiveCompare(name) == .orderedSame
        }) {
            return exact
        }
        let close = lists.filter { $0.title.localizedStandardContains(name) }
        guard let only = close.first else { throw AdBlockerRefusal("There’s no filter list called “\(name)”.") }
        guard close.count == 1 else {
            throw AdBlockerRefusal("“\(name)” could be \(close.map(\.title).formatted(.list(type: .or))).")
        }
        return only
    }

    static func adBlockerStatus(in application: BrowserMacApplication) -> [String: Any] {
        let state = application.browser.core.state.filterLists
        return [
            "ok": true,
            "isOn": state.isOn,
            "updates": state.schedule.name,
            "lists": filterLists(in: application).map { entry -> [String: Any] in
                var row: [String: Any] = [
                    "id": entry.id.uuidString, "name": entry.title, "group": String(localized: entry.group.title),
                    "isOn": entry.isOn, "isAdded": entry.added != nil,
                ]
                if let address = entry.added?.url { row["url"] = address }
                if let note = entry.note { row["note"] = String(localized: note) }
                return row
            },
            "rules": state.customFilters.split(whereSeparator: \.isNewline).map(String.init),
            "pausedSites": Set(pausedSites(in: application).map(\.origin.displayName)).sorted(),
        ]
    }
}

/// The Ad Blocker from the command line: what its settings show, and every change they make.
extension OhmMacExternalAgentHost {
    /// Does what `ohm adblock` asks, and answers how the Ad Blocker stands then.
    func controlAdBlocker(_ params: [String: Any]) async -> [String: Any] {
        let verb = params["verb"] as? String ?? "status"
        let words = params["words"] as? [String] ?? []
        if verb != "status" {
            let summary = String(localized: "Change the Ad Blocker: \(([verb] + words).joined(separator: " "))")
            guard await confirmDeviceControl(summary: summary, site: String(localized: "Ad Blocker")) else {
                return ["ok": false, "error": "Cancelled in Ohm."]
            }
        }
        return await OhmOhmBrowserBridge.applyAdBlocker(
            verb: verb, words: words, text: params["text"] as? String, in: application)
    }
}
