import Foundation

/// The Ad Blocker from the command line: what its settings show, and every change they make.
extension OhmMacExternalAgentHost {
    // MARK: - Types

    private struct Refusal: Error {
        let message: String

        init(_ message: String) { self.message = message }
    }

    // MARK: - Actions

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
        do {
            try await changeAdBlocker(verb, words, text: params["text"] as? String)
        } catch {
            let message =
                (error as? Refusal)?.message ?? (error as? OhmKernel.FilterListFailure)?.message
                ?? (error as? Rejection)?.explanation ?? error.localizedDescription
            return ["ok": false, "error": message]
        }
        return adBlockerStatus
    }

    private func changeAdBlocker(_ verb: String, _ words: [String], text: String?) async throws {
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
            for entry in try words.map(filterList) { entry.setOn(verb == "enable", in: core) }
            await application.filterLists.check()
        case "remove":
            for entry in try words.map(filterList) {
                guard entry.added != nil else {
                    throw Refusal("“\(entry.title)” comes with Ohm, so it can only be disabled.")
                }
                _ = try core.send(RemoveCustomFilterList(id: entry.id))
            }
        case "update":
            guard application.filterLists.isOnline else { throw Refusal("This Mac is offline.") }
            _ = try core.send(RefreshFilterLists())
            await application.filterLists.check()
        case "rule":
            let own = core.state.filterLists.customFilters
            let lines = Set(own.split(whereSeparator: \.isNewline).map(String.init))
            let new = words.filter { !lines.contains($0) }.joined(separator: "\n")
            if let problem = try core.query(CheckFilters(text: new)).first {
                throw Refusal("\(String(localized: problem.kind.text)) \(new.split(separator: "\n")[problem.line - 1])")
            }
            guard !new.isEmpty else { return }
            _ = try core.send(SetCustomFilters(text: own.isEmpty || own.hasSuffix("\n") ? own + new : own + "\n" + new))
        case "pause", "resume":
            for site in words {
                guard let origin = SiteOrigin(domainInput: site) else { throw Refusal("“\(site)” isn’t a website.") }
                try setBlocking(verb == "resume", on: origin)
            }
        default: throw Refusal("Unknown command “\(verb)”.")
        }
    }

    /// Pauses the Space on screen, as its settings do, and resumes every Space the site is paused in.
    private func setBlocking(_ blocks: Bool, on origin: SiteOrigin) throws {
        let browser = application.browser
        let spaceIDs =
            blocks
            ? pausedSites.filter { $0.origin == origin }.map(\.spaceID)
            : [browser.spaceModel(browser.selectedSpaceID)].compactMap(\.self)
                .filter { !application.spaceAccess.isLocked($0) }.map(\.id)
        guard blocks || !spaceIDs.isEmpty else { throw Refusal("Unlock this Space first.") }
        for id in spaceIDs {
            _ = try browser.core.send(SetSiteContentBlocking(spaceID: id, origin: origin, blocks: blocks))
        }
    }

    // MARK: - Actions - Reading

    private var filterLists: [OrbitFilterListEntry] {
        OrbitFilterListEntry.grouped(application.browser.core.state.filterLists, matching: "").flatMap(\.lists)
    }

    private var pausedSites: [SiteContentBlocking] {
        OrbitAdBlockerSettingsPane.pausedSites(of: application.browser, access: application.spaceAccess)
    }

    /// The one list called `name`, or whose address or ID it is.
    private func filterList(_ name: String) throws -> OrbitFilterListEntry {
        let lists = filterLists
        if let exact = lists.first(where: {
            $0.title.localizedCaseInsensitiveCompare(name) == .orderedSame || $0.added?.url == name
                || $0.id.uuidString.caseInsensitiveCompare(name) == .orderedSame
        }) {
            return exact
        }
        let close = lists.filter { $0.title.localizedStandardContains(name) }
        guard let only = close.first else { throw Refusal("There’s no filter list called “\(name)”.") }
        guard close.count == 1 else {
            throw Refusal("“\(name)” could be \(close.map(\.title).formatted(.list(type: .or))).")
        }
        return only
    }

    private var adBlockerStatus: [String: Any] {
        let state = application.browser.core.state.filterLists
        return [
            "ok": true,
            "isOn": state.isOn,
            "updates": state.schedule.name,
            "lists": filterLists.map { entry -> [String: Any] in
                var row: [String: Any] = [
                    "id": entry.id.uuidString, "name": entry.title, "group": String(localized: entry.group.title),
                    "isOn": entry.isOn, "isAdded": entry.added != nil,
                ]
                if let address = entry.added?.url { row["url"] = address }
                if let note = entry.note { row["note"] = String(localized: note) }
                return row
            },
            "rules": state.customFilters.split(whereSeparator: \.isNewline).map(String.init),
            "pausedSites": Set(pausedSites.map(\.origin.displayName)).sorted(),
        ]
    }
}
