import Foundation
import OhmAgentRuntime
import OhmCore
import OhmPageProbe

extension OhmOhmBrowserBridge {
    // MARK: - Types

    /// How far a document's errors were told: the last console message and request read of it.
    struct DevErrorCursor {
        let pageID: UUID
        let navigationCount: Int
        var place: BrowserPage.DevActivityPlace
    }

    // MARK: - Static Variables

    private static let maxNewDevErrors = 8
    private static let maxDevErrorChars = 240
    private static let maxHeadlineChars = 120

    // MARK: - Actions - Inspection

    /// Inspects an element by snapshot `ref`, CSS `selector`, or viewport `(x, y)` point.
    /// Routes through `EnginePage` so both WebKit and Chromium tabs share identical component-to-source,
    /// owner stack, computed CSS, role/name, and WCAG contrast inspection.
    /// Falls back to `.agent` world on Vault-filled documents so `.page` scripts never run beside filled secrets.
    func inspectElement(tabID: UUID, ref: String?, selector: String?, x: Double?, y: Double?) async throws
        -> PageDevToolsInspection
    {
        guard !browser.isPrivateBrowsing else {
            throw BrowserBridgeError.scriptError("Element inspection is blocked in Private browsing.")
        }
        guard let space = unlockedSpaceForDevTools(tabID) else {
            throw BrowserBridgeError.tabNotFound(tabID)
        }
        guard !application.spaceAccess.isLocked(space) else {
            throw BrowserBridgeError.tabNotFound(tabID)
        }
        let targetPage = try page(tabID, reading: true)
        guard !targetPage.isPrivateBrowsing else {
            throw BrowserBridgeError.scriptError("Element inspection is blocked in Private browsing.")
        }
        await settle(targetPage)

        let allowPageWorld =
            !application.vault.hasTrackedSecrets(forTab: tabID)
            && !application.vault.isVaultFilledDocument(
                forTab: tabID, documentToken: targetPage.committedNavigationCount)

        var pathSteps: [PageDevToolsDOMStep]?
        var resolvedSelector = selector
        var resolvedX = x
        var resolvedY = y

        if let ref, !ref.isEmpty {
            let resolved =
                try await probe(targetPage, world: .agent).evaluateJSON(
                    PageDevToolsScript.resolveRefPathScript(ref: ref)) as? [String: Any]
            if resolved?["crossOrigin"] as? Bool == true {
                throw BrowserBridgeError.scriptError("Cannot inspect elements inside cross-origin frames.")
            }
            guard resolved?["ok"] as? Bool == true else {
                throw BrowserBridgeError.scriptError(
                    resolved?["error"] as? String ?? "Reference \(ref) was not found in the current snapshot.")
            }
            if let rawSteps = resolved?["steps"],
                JSONSerialization.isValidJSONObject(rawSteps),
                let data = try? JSONSerialization.data(withJSONObject: rawSteps),
                let decoded = try? JSONDecoder().decode([PageDevToolsDOMStep].self, from: data),
                !decoded.isEmpty
            {
                pathSteps = decoded
                resolvedSelector = nil
                resolvedX = nil
                resolvedY = nil
            } else {
                resolvedX = (resolved?["x"] as? NSNumber)?.doubleValue
                resolvedY = (resolved?["y"] as? NSNumber)?.doubleValue
                resolvedSelector = nil
            }
        }

        let inspectWorld: PageScriptWorld = allowPageWorld ? .page : .agent
        let script = PageDevToolsScript.inspectElementScript(
            ref: ref, selector: resolvedSelector, x: resolvedX, y: resolvedY, pathSteps: pathSteps)
        let raw = try await probe(targetPage, world: inspectWorld).evaluateJSON(script)
        let knownSecrets = application.vault.recentSecrets(forTab: tabID)
        guard let inspection = PageDevToolsScript.parseInspection(from: raw, knownSecrets: knownSecrets) else {
            throw BrowserBridgeError.scriptError("Could not parse element inspection result.")
        }
        return inspection
    }

    // MARK: - Actions - Loopback Telemetry

    /// Returns true only when AI/Ask is enabled and `tabID` is a non-private, non-hidden-copy,
    /// unlocked-Space tab on a strict loopback dev origin (`localhost`, `127.x.y.z`, `[::1]`, `*.localhost`).
    func shouldKeepTelemetryAlive(for tabID: UUID) -> Bool {
        guard OhmAIFeatures.shared.isEnabled,
            application.ohm.intelligence != nil,
            hiddenCopies.page(tabID) == nil,
            !browser.isPrivateBrowsing,
            unlockedSpaceForDevTools(tabID) != nil,
            let page = application.pages.residentPage(ofTab: tabID),
            !page.isPrivateBrowsing,
            let urlString = page.live.url,
            let url = URL(string: urlString)
        else { return false }
        return PageDevToolsScript.isLoopbackDevOrigin(url)
    }

    /// Enables continuous bounded telemetry on a loopback dev tab when AI/Ask is enabled.
    /// Non-loopback, Private, and locked-Space tabs are untouched (zero overhead).
    @discardableResult
    func enableLoopbackTelemetryIfNeeded(for tabID: UUID) -> Bool {
        guard shouldKeepTelemetryAlive(for: tabID),
            let page = application.pages.residentPage(ofTab: tabID)
        else { return false }
        let enginePage = page.enginePage
        if observed[tabID] != enginePage.id, enginePage.observeActivity(true) {
            observed[tabID] = enginePage.id
            return true
        }
        return observed[tabID] == enginePage.id
    }

    /// Reads distinct uncaught errors, hydration mismatches, and failed/5xx same-origin requests
    /// recorded on the document `tabID` shows since the previous `newDevErrors(for:)` call, on local dev pages alone.
    func newDevErrors(for tabID: UUID) async -> [String] {
        guard shouldKeepTelemetryAlive(for: tabID), let page = application.pages.residentPage(ofTab: tabID)
        else { return [] }

        let enginePage = page.enginePage
        let told = devErrorCursors[tabID].flatMap {
            $0.pageID == enginePage.id && $0.navigationCount == page.committedNavigationCount ? $0 : nil
        }
        // What an earlier document met is not this one's.
        var cursor =
            told
            ?? DevErrorCursor(
                pageID: enginePage.id, navigationCount: page.committedNavigationCount, place: page.devDocumentStart)
        let consoleLog = enginePage.console(after: cursor.place.message)
        let networkLog = enginePage.network(after: cursor.place.request)
        cursor.place.message = consoleLog.messages.last?.sequence ?? cursor.place.message
        cursor.place.request = networkLog.requests.last?.sequence ?? cursor.place.request
        devErrorCursors[tabID] = cursor
        guard !consoleLog.messages.isEmpty || !networkLog.requests.isEmpty else { return [] }

        let knownSecrets = application.vault.recentSecrets(forTab: tabID)
        let pageOrigin = page.live.url.flatMap(URL.init(string:)).flatMap(ProbeScript.originString(for:))?.lowercased()
        var seen: Set<String> = []
        var items: [String] = []

        func push(_ raw: String) {
            guard items.count < Self.maxNewDevErrors else { return }
            let clean = SecretRedactor.redact(raw, knownSecrets: knownSecrets)
                .replacingOccurrences(of: "\n", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !clean.isEmpty else { return }
            let bounded =
                clean.count > Self.maxDevErrorChars
                ? String(clean.prefix(Self.maxDevErrorChars - 1)) + "…"
                : clean
            if seen.insert(bounded).inserted {
                items.append(bounded)
            }
        }

        for msg in consoleLog.messages where msg.level == .error {
            let prefix = PageDevToolsScript.isHydrationError(msg.text) ? "[hydration] " : ""
            push("\(prefix)\(msg.text)")
        }

        for req in networkLog.requests {
            let isFailed = req.failure != nil || req.status >= 500
            guard isFailed else { continue }
            guard Self.isSameOrigin(req.url, pageOrigin: pageOrigin) else { continue }
            let method = req.method.isEmpty ? "GET" : req.method.uppercased()
            let detail = req.failure.map { " (\($0))" } ?? ""
            let statusText = req.status > 0 ? "HTTP \(req.status)" : "failed"
            push("\(method) \(req.url) -> \(statusText)\(detail)")
        }

        return items
    }

    /// Compact summary of live errors on a loopback dev tab, ready for composer ghost-text whispers.
    func loopbackErrorSummary(for tabID: UUID) async -> PageDevToolsErrorSummary? {
        guard shouldKeepTelemetryAlive(for: tabID),
            let page = application.pages.residentPage(ofTab: tabID)
        else { return nil }

        let enginePage = page.enginePage
        let start = page.devDocumentStart
        let consoleLog = enginePage.console(after: max(start.message, consoleRead[tabID] ?? 0))
        let networkLog = enginePage.network(after: max(start.request, networkRead[tabID] ?? 0))
        let knownSecrets = application.vault.recentSecrets(forTab: tabID)
        let pageOrigin = page.live.url.flatMap(URL.init(string:)).flatMap(ProbeScript.originString(for:))?.lowercased()

        var seenConsole: Set<String> = []
        var hydrationCount = 0
        var headline: String?

        for msg in consoleLog.messages where msg.level == .error {
            let redacted = SecretRedactor.redact(msg.text, knownSecrets: knownSecrets)
                .replacingOccurrences(of: "\n", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !redacted.isEmpty, seenConsole.insert(redacted).inserted else { continue }
            let isHydration = PageDevToolsScript.isHydrationError(msg.text)
            if isHydration { hydrationCount += 1 }
            if headline == nil {
                let prefix = isHydration ? "[hydration] " : ""
                let raw = "\(prefix)\(redacted)"
                headline =
                    raw.count > Self.maxHeadlineChars
                    ? String(raw.prefix(Self.maxHeadlineChars - 1)) + "…"
                    : raw
            }
        }

        var seenRequests: Set<String> = []
        for req in networkLog.requests {
            guard req.failure != nil || req.status >= 500,
                Self.isSameOrigin(req.url, pageOrigin: pageOrigin)
            else { continue }
            let method = req.method.isEmpty ? "GET" : req.method.uppercased()
            let safeURL = SecretRedactor.redact(req.url, knownSecrets: knownSecrets)
            let statusText = req.status > 0 ? "HTTP \(req.status)" : "failed"
            let key = "\(method) \(safeURL) -> \(statusText)"
            guard seenRequests.insert(key).inserted else { continue }
            if headline == nil {
                headline =
                    key.count > Self.maxHeadlineChars
                    ? String(key.prefix(Self.maxHeadlineChars - 1)) + "…"
                    : key
            }
        }

        let total = seenConsole.count + seenRequests.count
        guard total > 0 else { return nil }
        return PageDevToolsErrorSummary(
            consoleErrors: seenConsole.count,
            hydrationErrors: hydrationCount,
            failedRequests: seenRequests.count,
            headline: headline)
    }

    func clearDevToolsCursors(for tabID: UUID) {
        devErrorCursors.removeValue(forKey: tabID)
    }

    // MARK: - Actions - Helpers

    private func unlockedSpaceForDevTools(_ tabID: UUID) -> SpaceModel? {
        guard !takenOut().contains(tabID) else { return nil }
        if let spaceID = hiddenCopies.spaceID(tabID) {
            return spaces().first { $0.id == spaceID }
        }
        return locate(tabID)?.0
    }

    private static func isSameOrigin(_ rawURL: String, pageOrigin: String?) -> Bool {
        guard let pageOrigin, let url = URL(string: rawURL),
            let origin = ProbeScript.originString(for: url)
        else { return false }
        return origin.lowercased() == pageOrigin
    }
}
