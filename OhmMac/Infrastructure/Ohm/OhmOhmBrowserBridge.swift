import AppKit
import OhmAgentRuntime
import OhmCore
import OhmMemory
import OhmPageProbe
import WebKit

/// Ohm's browser tools over Ohm: Ask's agents see and drive the tabs of
/// the person's own Spaces through it, the same on WebKit and Chromium,
/// since every page script runs in the page's agent world through
/// `EnginePage`, and clicks, hovers, typing and keys reach the page as the
/// engine's trusted input. A locked Space, a private window and a tab showing
/// one of Ohm's own views stay out of reach, and Ohm's dispatcher asks the
/// person before any action its trust dial holds back.
///
/// A tab Ask works on renders and keeps its console and network for Ask, and
/// shows Ohm's agent badge with its Stop button when the person lets
/// agents use Ohm, until the turn ends; nothing of it exists before.
///
/// Ohm's own `PageSnapshot`, `AgentToolResult` and `BrowserStore` keep
/// their names here; Ohm's are spelled with their module.
@MainActor
final class OhmOhmBrowserBridge: OhmBrowserBridge {
    // MARK: - Static Variables

    private static let scriptTimeout: Duration = .seconds(15)
    private static let fetchTimeout: Duration = .seconds(90)
    private static let loadTimeout: Duration = .seconds(8)
    private static let inputTimeout: Duration = .seconds(10)
    private static let untrustedNote =
        "The page's engine took the input as script events, which some pages ignore. If nothing changed, try another way."
    /// Input types a person fills through a picker, which typed keys miss.
    private static let pickerInputs: Set<String> = [
        "date", "datetime-local", "time", "month", "week", "color", "range", "file",
    ]

    // MARK: - Variables

    /// Called when the person stops Ask on a tab with the badge's Stop
    /// button, or disconnects it in Settings › Agents.
    var onPersonStopped: (() -> Void)?

    private unowned let application: BrowserMacApplication
    /// The refs and outline of each tab's latest snapshot.
    private var refs: [UUID: [PageRef]] = [:]
    private var trees: [UUID: String] = [:]
    private var generation = 0
    /// What Ask holds of each tab's page this turn, by the engine page's ID:
    /// rendering, and its console and network.
    private var held: [UUID: UUID] = [:]
    private var observed: [UUID: UUID] = [:]
    /// The console and network sequence each tab's reads start after.
    private var consoleRead: [UUID: Int64] = [:]
    private var networkRead: [UUID: Int64] = [:]
    /// Ask's session in Ohm's agent badge, and the tabs it shows on.
    private var agentSessionID: UUID?
    private var badged: Set<UUID> = []
    /// The replayable steps each traced tab's Ask turn took, in memory
    /// only; none exist until a turn starts tracing its tab.
    private var skillTraces: [UUID: OhmSkillTrace] = [:]

    // MARK: - Initializers

    init(application: BrowserMacApplication) {
        self.application = application
    }

    // MARK: - Actions - Turns

    /// Lets go of every tab Ask held, as its last turn ends: pages stop
    /// rendering and keeping activity for it, and the agent badge goes.
    func release() {
        for (tabID, pageID) in held where agentEnginePage(tabID)?.id == pageID {
            agentEnginePage(tabID)?.holdRendering(false, size: .zero)
        }
        for (tabID, pageID) in observed where agentEnginePage(tabID)?.id == pageID {
            agentEnginePage(tabID)?.observeActivity(false)
        }
        held.removeAll()
        observed.removeAll()
        consoleRead.removeAll()
        networkRead.removeAll()
        badged.removeAll()
        if let agentSessionID { _ = try? core.send(EndAgentSession(sessionID: agentSessionID)) }
        agentSessionID = nil
    }

    // MARK: - Actions - Tabs

    func listTabs(includePrivate: Bool) async -> [AgentTabSummary] {
        let active = await activeTabID()
        return spaces().flatMap { space in
            space.tabs.models.filter { $0.nativeView == nil }.map { summary(of: $0, in: space, activeID: active) }
        }
    }

    func activeTabID() async -> UUID? {
        guard let space = browser.shownSpace, !application.spaceAccess.isLocked(space) else { return nil }
        return browser.selectedTabID(in: space.id)
    }

    func listSpaces() async -> [AgentSpaceSummary] {
        let shown = browser.shownSpace?.id
        return spaces().map {
            AgentSpaceSummary(
                id: $0.id, name: $0.settings.name, isActive: $0.id == shown, tabCount: $0.tabs.models.count)
        }
    }

    func openTab(url: URL, background: Bool) async throws -> AgentTabSummary {
        poisonSkillTraces()
        guard let space = browser.shownSpace, !application.spaceAccess.isLocked(space),
            let id = browser.openNewTab(url: url, in: space.id)
        else { throw BrowserBridgeError.navigationFailed(url.absoluteString) }
        if !background { browser.selectTab(id) }
        guard let (space, tab) = locate(id) else { throw BrowserBridgeError.tabNotFound(id) }
        return summary(of: tab, in: space, activeID: await activeTabID())
    }

    func closeTab(id: UUID) async -> Bool {
        poisonSkillTraces()
        guard locate(id) != nil else { return false }
        forget(id)
        return browser.closeTab(id)
    }

    func focusTab(id: UUID) async -> Bool {
        poisonSkillTraces()
        guard let (space, _) = locate(id) else { return false }
        browser.selectSpace(space.id)
        browser.selectTab(id)
        return true
    }

    func switchEngine(tabID: UUID, compatibility: Bool) async -> Bool { false }

    func navigate(tabID: UUID, action: String, url: URL?) async throws -> AgentTabSummary {
        let page = try page(tabID)
        poisonSkillTraces(tabID)
        switch action.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "goto":
            guard let url, url.webScheme != nil else { throw BrowserBridgeError.navigationFailed("Missing URL") }
            page.load(URLRequest(url: url))
        case "back": _ = try await probe(page).evaluate("history.back()")
        case "forward": _ = try await probe(page).evaluate("history.forward()")
        case "reload": _ = try await probe(page).evaluate("location.reload()")
        default: throw BrowserBridgeError.unsupportedAction("navigate(\(action))")
        }
        forget(tabID)
        await settle(page)
        guard let (space, tab) = locate(tabID) else { throw BrowserBridgeError.tabNotFound(tabID) }
        return summary(of: tab, in: space, activeID: await activeTabID())
    }

    func searchHistory(query: String, domain: String?, limit: Int) async throws -> [AgentHistoryEntry] {
        let terms = query.lowercased().split(whereSeparator: \.isWhitespace)
        let domain = domain?.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        let found = spaces().flatMap { space in
            space.history.entries.compactMap { entry -> (Date, AgentHistoryEntry)? in
                let text = (entry.url + " " + entry.title).lowercased()
                guard terms.allSatisfy({ text.contains($0) }), let url = URL(string: entry.url),
                    url.webScheme != nil, let host = url.host()?.lowercased()
                else { return nil }
                if let domain, !domain.isEmpty, host != domain, !host.hasSuffix("." + domain) { return nil }
                return (
                    entry.lastVisitedAt,
                    AgentHistoryEntry(
                        url: entry.url, title: entry.title, spaceName: space.settings.name,
                        lastVisitedAt: entry.lastVisitedAt.ISO8601Format())
                )
            }
        }
        return found.sorted { $0.0 > $1.0 }.prefix(limit).map(\.1)
    }

    // MARK: - Actions - Memory

    /// The memory a turn asked now may reach: the Space its thread was bound
    /// to when sent, else the one the window shows, the page the prompt
    /// carries or else the tab shown there, and the thread's project folder.
    /// A locked Space, a private or borrowed one, or none gives private
    /// access, which reads no memory at all; a bound Space that is no longer
    /// unlocked never falls back to another.
    func memoryOrigin(for request: BrowserAskTurnRequest) -> (spaceID: UUID?, access: MemoryAccessContext) {
        let space =
            if let requestedID = request.spaceID {
                spaces().first { $0.id == requestedID }
            } else {
                browser.shownSpace.flatMap { shown in spaces().first { $0.id == shown.id } }
            }
        let tab = browser.shownTab.flatMap { $0.nativeView == nil ? $0.url : nil }
        let page = (request.page?.address ?? tab).flatMap(URL.init(string:)).flatMap { $0.webScheme == nil ? nil : $0 }
        let folder = request.workspacePath.map { URL(fileURLWithPath: $0, isDirectory: true) }
        return (
            space?.id,
            MemoryAccessContext(
                spaceID: space?.id.memorySpaceID, isPrivateSpace: space == nil, origin: page?.absoluteString,
                projectSlug: folder?.lastPathComponent.lowercased(), projectPath: folder?.path,
                turnID: request.turnID)
        )
    }

    func recall(query: String, sources: Set<RecallHit.Source>, access: MemoryAccessContext, limit: Int) async
        -> [[RecallHit]]
    {
        guard !access.isPrivateSpace, let spaceID = access.spaceID.flatMap(UUID.init(uuidString:)),
            let space = spaces().first(where: { $0.id == spaceID })
        else { return [] }
        let words = Set(query.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init))
        var lists: [[RecallHit]] = []
        if sources.contains(.browserHistory) {
            let pages = space.history.entries.compactMap { entry -> (entry: HistoryEntryState, score: Int)? in
                guard URL(string: entry.url)?.webScheme != nil else { return nil }
                let text = (entry.url + " " + entry.title).lowercased()
                let score = words.count { text.contains($0) }
                return score > 0 ? (entry, score) : nil
            }
            lists.append(
                pages.sorted {
                    $0.score != $1.score ? $0.score > $1.score : $0.entry.lastVisitedAt > $1.entry.lastVisitedAt
                }.prefix(limit).map { page in
                    RecallHit(
                        id: "history:\(page.entry.id.uuidString.lowercased())", source: .browserHistory,
                        title: Self.scrubbed(page.entry.title, limit: 200), snippet: "",
                        pathOrURL: Self.scrubbed(page.entry.url, limit: 2_000), spaceID: access.spaceID,
                        score: Double(page.score), updatedAt: page.entry.lastVisitedAt)
                })
        }
        if sources.contains(.askTurn), let ask = application.intelligence?.ask {
            // Only the prompt and the final reply: never reasoning, tool steps or their results.
            lists.append(
                ask.finishedTurns(in: spaceID, matching: query, limit: limit).map { turn in
                    RecallHit(
                        id: "ask:\(turn.id.uuidString.lowercased())", source: .askTurn,
                        title: Self.scrubbed(turn.prompt, limit: 200), snippet: Self.scrubbed(turn.reply, limit: 600),
                        pathOrURL: Self.scrubbed(turn.attachedPage?.address ?? "", limit: 2_000),
                        spaceID: access.spaceID, score: 0, updatedAt: turn.startedAt)
                })
        }
        return lists
    }

    /// `text` with its credentials redacted, cut to `limit` characters.
    private static func scrubbed(_ text: String, limit: Int) -> String {
        let clean = MemoryRiskScanner.scrubSecrets(OhmSecretScrubber.scrub(text)).scrubbed
        return clean.count > limit ? String(clean.prefix(limit - 1)) + "…" : clean
    }

    // MARK: - Actions - Pages

    func snapshot(tabID: UUID, interactiveOnly: Bool, showHidden: Bool, selector: String?) async throws
        -> AgentSnapshotResult
    {
        try await snapshot(
            tabID: tabID, interactiveOnly: interactiveOnly, showHidden: showHidden, selector: selector, rootRef: nil)
    }

    func snapshot(tabID: UUID, interactiveOnly: Bool, showHidden: Bool, selector: String?, rootRef: String?)
        async throws -> AgentSnapshotResult
    {
        let page = try page(tabID)
        await settle(page)
        generation += 1
        let snapshot = try await probe(page).snapshot(
            generation: generation, interactiveOnly: interactiveOnly, showHidden: showHidden, selector: selector,
            rootRef: rootRef, previousTree: trees[tabID])
        refs[tabID] = snapshot.refs
        trees[tabID] = snapshot.tree
        if rootRef == nil {
            recordSkillStep(
                CompiledSkillTraceStep(action: .extractText, selector: selector ?? "body", outputKey: "read"), on: tabID)
        }
        return AgentSnapshotResult(snapshot: snapshot)
    }

    func readPage(tabID: UUID) async throws -> AgentPageReadResult {
        let page = try page(tabID)
        await settle(page)
        let content = try await probe(page).read()
        recordSkillStep(CompiledSkillTraceStep(action: .extractText, selector: "body", outputKey: "read"), on: tabID)
        return AgentPageReadResult(
            title: content.title, url: page.live.url ?? "", paragraphs: content.blocks,
            links: content.links.map { AgentPageLink(text: $0.text, url: $0.url) })
    }

    func act(tabID: UUID, ref: String, action: String, text: String?) async throws -> AgentActResult {
        try await act(tabID: tabID, ref: ref, action: action, text: text, clearFirst: false)
    }

    func act(tabID: UUID, ref: String, action: String, text: String?, clearFirst: Bool) async throws
        -> AgentActResult
    {
        let page = try page(tabID)
        let known = refs[tabID]?.first { $0.raw == ref || "e\($0.elementIndex)" == ref }
        let kind = Self.action(action, text: text, clearFirst: clearFirst)
        let probe = probe(page)
        let target = known?.raw ?? ref
        // Resolved before acting, while the element is still on the page.
        let traced = skillTraces[tabID] == nil ? nil : await skillTraceStep(kind, ref: known, probe: probe)
        let result: PageActionResult
        var trusted = true
        if let native = try await actNatively(kind, on: target, origin: known?.origin, page: page, probe: probe) {
            (result, trusted) = native
        } else {
            result = try await probe.act(ref: target, action: kind, expectedOrigin: known?.origin)
        }
        if result.navigatedURL != nil { forget(tabID) }
        switch traced {
        case nil, .ignore?: break
        case .poison?: poisonSkillTraces(tabID)
        case .record(var step)?:
            step.succeeded = result.succeeded
            recordSkillStep(step, on: tabID)
        }
        let detail = result.error ?? (trusted ? "" : Self.untrustedNote)
        return AgentActResult(ok: result.succeeded, ref: ref, action: action, detail: detail)
    }

    func clickAtPoint(tabID: UUID, x: Double, y: Double) async throws -> AgentActResult {
        let page = try page(tabID)
        poisonSkillTraces(tabID)
        let point = PagePoint(x: x, y: y)
        page.pointAgent(at: point, presses: true)
        let delivered = await deliver([.click(at: point)], to: page)
        return AgentActResult(
            ok: delivered != nil, ref: "", action: "click_point",
            detail: delivered == nil ? "The page did not take the click." : delivered == true ? "" : Self.untrustedNote)
    }

    func dragPoint(tabID: UUID, fromX: Double, fromY: Double, toX: Double, toY: Double, steps: Int) async throws
        -> AgentActResult
    {
        let page = try page(tabID)
        poisonSkillTraces(tabID)
        page.pointAgent(at: PagePoint(x: toX, y: toY), presses: true)
        let result = ProbeScript.decodeActionResult(
            from: try await probe(page).evaluateJSON(
                ProbeScript.coordinateDragScript(fromX: fromX, fromY: fromY, toX: toX, toY: toY, steps: steps)))
        return AgentActResult(
            ok: result.succeeded, ref: "", action: "drag_point", detail: result.error ?? Self.untrustedNote)
    }

    func waitForNavigationSettle(tabID: UUID, timeoutMs: Int) async {
        guard let page = try? page(tabID) else { return }
        await settle(page, timeout: .milliseconds(max(0, timeoutMs)))
    }

    func waitForSelector(tabID: UUID, selector: String, timeoutMs: Int) async throws -> Bool {
        let found = try await probe(page(tabID)).waitForSelector(selector, timeoutMs: timeoutMs)
        if found {
            recordSkillStep(
                CompiledSkillTraceStep(action: .waitForSelector, selector: selector, timeoutMs: timeoutMs), on: tabID)
        }
        return found
    }

    func detectChallenge(tabID: UUID) async throws -> ChallengeDescriptor? {
        try await probe(page(tabID)).detectChallenge()
    }

    func evaluateReadOnly(tabID: UUID, expression: String) async throws -> String {
        let queries = ["title", "url", "selection", "headings", "status_text", "visible_text", "links_count"]
        let trimmed = expression.trimmingCharacters(in: .whitespacesAndNewlines)
        let safe =
            AgentToolDispatcher.safeEvaluateExpression(for: trimmed.lowercased())
            ?? queries.compactMap(AgentToolDispatcher.safeEvaluateExpression(for:)).first { $0 == trimmed }
        guard let safe else {
            throw BrowserBridgeError.scriptError("Only Ohm's read-only page queries run here.")
        }
        return try await probe(page(tabID)).evaluate(safe)
    }

    func evaluateScript(tabID: UUID, expression: String) async throws -> String {
        try await evaluateScript(tabID: tabID, expression: expression, inPageWorld: false)
    }

    func evaluateScript(tabID: UUID, expression: String, inPageWorld: Bool) async throws -> String {
        poisonSkillTraces(tabID)
        return try await probe(page(tabID), world: inPageWorld ? .page : .agent).evaluate(expression)
    }

    func fetchWithCookies(tabID: UUID, url: URL, maxBytes: Int) async throws -> AgentFetchedResource {
        let page = try page(tabID)
        await settle(page)
        let answer =
            try await probe(page, timeout: Self.fetchTimeout).evaluateJSON(Self.fetchScript(url, maxBytes: maxBytes))
            as? [String: Any]
        if let error = answer?["error"] as? String { throw BrowserBridgeError.scriptError(error) }
        guard let encoded = answer?["base64"] as? String, let data = Data(base64Encoded: encoded) else {
            throw BrowserBridgeError.scriptError("The page answered no file.")
        }
        return AgentFetchedResource(
            data: data, status: answer?["status"] as? Int ?? 0, mimeType: answer?["type"] as? String,
            finalURL: answer?["url"] as? String ?? url.absoluteString,
            suggestedFileName: (answer?["disposition"] as? String).flatMap(Self.fileName(inDisposition:)))
    }

    func listWebMCPTools(tabID: UUID) async throws -> [WebMCPToolDescriptor] {
        try await probe(page(tabID)).webMCPTools()
    }

    func callWebMCPTool(tabID: UUID, name: String, argumentsJSON: String) async throws -> WebMCPCallResult {
        poisonSkillTraces(tabID)
        return try await probe(page(tabID)).callWebMCPTool(name: name, argumentsJSON: argumentsJSON)
    }

    func screenshot(tabID: UUID, annotated: Bool) async throws -> Data {
        try await screenshot(tabID: tabID, annotated: annotated, fullPage: false)
    }

    func screenshot(tabID: UUID, annotated: Bool, fullPage: Bool) async throws -> Data {
        let page = try page(tabID)
        await settle(page)
        let enginePage = page.enginePage
        let image: Data?
        if fullPage {
            image = try? await enginePage.export(.png)
        } else {
            image = await withCheckedContinuation { continuation in
                enginePage.capture { continuation.resume(returning: $0) }
            }
        }
        guard let image, !image.isEmpty else {
            throw BrowserBridgeError.scriptError("The page shows nothing to capture.")
        }
        guard annotated, !fullPage else { return image }
        let outline = try await snapshot(tabID: tabID, interactiveOnly: true, showHidden: false, selector: nil)
        let viewport = try await probe(page).evaluateJSON("[innerWidth, innerHeight]") as? [Double]
        let size = viewport.flatMap { $0.count == 2 ? CGSize(width: $0[0], height: $0[1]) : nil } ?? .zero
        return Self.annotate(image, with: outline.annotatedOverlays, viewport: size) ?? image
    }

    func exportPDF(tabID: UUID) async throws -> Data {
        let page = try page(tabID)
        await settle(page)
        do {
            return try await page.enginePage.export(.pdf)
        } catch {
            throw BrowserBridgeError.scriptError("The page couldn't be saved as a PDF.")
        }
    }

    func consoleEntries(tabID: UUID, level: AgentConsoleLevel?, limit: Int, clear: Bool) async throws
        -> [AgentConsoleEntry]
    {
        let log = try page(tabID).enginePage.console(after: consoleRead[tabID] ?? 0)
        if clear, let last = log.messages.last { consoleRead[tabID] = last.sequence }
        return log.messages.map { message in
            AgentConsoleEntry(
                level: Self.level(message.level), message: message.text,
                source: message.source.map { message.line > 0 ? "\($0):\(message.line)" : $0 },
                timestampMs: message.at.timeIntervalSince1970 * 1000)
        }
    }

    func networkEntries(tabID: UUID, statusMin: Int?, urlContains: String?, limit: Int, clear: Bool) async throws
        -> [AgentNetworkEntry]
    {
        let log = try page(tabID).enginePage.network(after: networkRead[tabID] ?? 0)
        if clear, let last = log.requests.last { networkRead[tabID] = last.sequence }
        return log.requests.map { request in
            AgentNetworkEntry(
                method: request.method.isEmpty ? "GET" : request.method, url: request.url,
                status: request.status == 0 ? nil : request.status, resourceType: request.resourceType,
                mimeType: request.mimeType, durationMs: request.duration, transferSize: Int(request.bytes),
                errorText: request.failure, timestampMs: request.started.timeIntervalSince1970 * 1000)
        }
    }

    /// The JSON and GraphQL responses the page-world tap kept of tab
    /// `tabID`, redacted, newer than `sinceMs` and whose URL holds
    /// `urlContains`. A tab of a private window or a locked Space answers
    /// none, as does a page with no tap, such as one Chromium hosts.
    func networkTap(tabID: UUID, sinceMs: Double?, urlContains: String?) async throws -> [NetworkTapEntry] {
        guard locate(tabID) != nil else { return [] }
        let page = try page(tabID)
        guard page.webKitEnginePage != nil else { return [] }
        let json = try await probe(page, world: .page).evaluate(
            NetworkTapScript.readScript(sinceMs: sinceMs, urlContains: urlContains))
        let entries = NetworkTapScript.decodeEntries(fromJSON: json)
        if let urlContains, !urlContains.isEmpty, !entries.isEmpty {
            recordSkillStep(
                CompiledSkillTraceStep(action: .readNetworkJSON, selector: urlContains, outputKey: "json"), on: tabID)
        }
        return entries
    }

    // MARK: - Actions - Compiled Skills

    /// Starts tracing the replayable steps Ask takes on tab `tabID` this
    /// turn, in memory only, when it shows a web page in an unlocked Space
    /// of a window that isn't private; answers that page's address.
    @discardableResult
    func beginSkillTrace(tabID: UUID) -> URL? {
        skillTraces[tabID] = nil
        guard let url = skillPageURL(tabID: tabID) else { return nil }
        skillTraces[tabID] = OhmSkillTrace(startURL: url)
        return url
    }

    /// Stops tracing tab `tabID` and answers what its turn did there.
    func endSkillTrace(tabID: UUID) -> OhmSkillTrace? {
        skillTraces.removeValue(forKey: tabID)
    }

    /// The web address tab `tabID` shows when it is in an unlocked Space of
    /// a window that isn't private, read without loading the tab.
    func skillPageURL(tabID: UUID) -> URL? {
        guard let (_, tab) = locate(tabID) else { return nil }
        let resident = application.pages.residentPage(ofTab: tabID)
        if resident?.webKitEnginePage?.isPrivate == true { return nil }
        guard let address = resident?.live.url ?? tab.url, let url = URL(string: address), url.webScheme != nil,
            url.host()?.isEmpty == false
        else { return nil }
        return url
    }

    /// Runs `script` in tab `tabID`'s page and answers its value as text,
    /// for a compiled skill's replay.
    func runSkillScript(tabID: UUID, _ script: String, world: PageScriptWorld = .agent) async throws -> String {
        try await probe(page(tabID), world: world).evaluate(script)
    }

    /// Clicks tab `tabID` at `x`, `y` with the engine's trusted input, for a
    /// compiled skill's replay; nil when the engine refused it.
    func clickForSkill(tabID: UUID, x: Double, y: Double) async throws -> Bool? {
        let page = try page(tabID)
        let point = PagePoint(x: x, y: y)
        page.pointAgent(at: point, presses: true)
        return await deliver([.click(at: point)], to: page)
    }

    private func recordSkillStep(_ step: CompiledSkillTraceStep, on tabID: UUID) {
        guard skillTraces[tabID] != nil else { return }
        skillTraces[tabID]?.steps.append(step)
    }

    /// Marks tab `tabID`'s trace, or every trace, as holding a step a
    /// compiled skill can't replay, so it is never distilled.
    private func poisonSkillTraces(_ tabID: UUID? = nil) {
        guard !skillTraces.isEmpty else { return }
        for id in skillTraces.keys where tabID == nil || id == tabID {
            skillTraces[id]?.isReplayable = false
        }
    }

    /// The trace step `kind` on `ref` makes: a click, a fill or a choice on
    /// a top-frame element that isn't sensitive, addressed by a CSS selector
    /// with its role and name as fallback. Focus and scrolling leave no
    /// step; anything else can't be replayed.
    private func skillTraceStep(_ kind: PageActionKind, ref: PageRef?, probe: OhmPageProbeExecutor) async
        -> OhmSkillTraceEvent
    {
        let action: CompiledSkillAction
        var value: String?
        switch kind {
        case .click: action = .click
        case .type(let text, _): (action, value) = (.fill, text)
        case .select(let choice): (action, value) = (.select, choice)
        case .focus, .scroll: return .ignore
        default: return .poison
        }
        guard let ref, !ref.isSensitive, ref.frameID == 0 else { return .poison }
        let selector = (try? await probe.evaluate(OhmLiveSkillPageDriver.selectorScript(forRef: ref.raw))) ?? ""
        let name = ref.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !selector.isEmpty || (!ref.role.isEmpty && !name.isEmpty) else { return .poison }
        return .record(
            CompiledSkillTraceStep(
                action: action, selector: selector, role: ref.role.isEmpty ? nil : ref.role,
                name: name.isEmpty ? nil : name, value: value))
    }

    // MARK: - Actions - Input

    /// Acts on `ref` with the engine's trusted input when the action is a
    /// click, hover, typing or keys: the page checks the ref, scrolls it into
    /// view and focuses a field, then the engine delivers the input there,
    /// as editors such as ProseMirror and Google Docs need. Nil leaves the
    /// action to the page script, as for a picker input or a key Ohm
    /// doesn't know; the flag says whether the engine's input was trusted.
    private func actNatively(
        _ kind: PageActionKind, on ref: String, origin: String?, page: BrowserPage, probe: OhmPageProbeExecutor
    ) async throws -> (PageActionResult, Bool)? {
        let inputs: (PagePoint) -> [EnginePageInput]
        let preparing: PageActionKind
        switch kind {
        case .click:
            (preparing, inputs) = (kind, { [.click(at: $0)] })
        case .hover:
            (preparing, inputs) = (kind, { [.hover(at: $0)] })
        case .type(let text, _):
            (preparing, inputs) = (kind, { _ in text.isEmpty ? [] : [.type(text)] })
        case .press(let keys):
            guard let presses = Self.presses(keys) else { return nil }
            (preparing, inputs) = (.press(keys: ""), { _ in presses })
        default:
            return nil
        }
        let prepared = try await probe.act(ref: ref, action: preparing, expectedOrigin: origin, prepareOnly: true)
        guard prepared.succeeded, let rect = prepared.rect else { return (prepared, true) }
        if case .type = kind {
            let focused = try await probe.evaluate(Self.focusedFieldScript)
            // Standard <input>/<textarea> controls fill cleanly via a single atomic in-page probe.act call (<2 ms)
            // without slow character-by-character native keystroke synthesis; reserve native typing for
            // contentEditable rich-text editors (ProseMirror, Quill, Slate, Docs) and embedded iframes.
            guard focused == "contenteditable" || focused == "iframe" else { return nil }
        }
        let point = PagePoint(x: rect.midX, y: rect.midY)
        if case .click = kind { page.pointAgent(at: point, presses: true) }
        if case .hover = kind { page.pointAgent(at: point, presses: false) }
        guard let trusted = await deliver(inputs(point), to: page) else { return nil }
        return (PageActionResult(succeeded: true, rect: rect, navigatedURL: page.live.url), trusted)
    }

    /// Delivers `inputs` to `page` in order with Ohm's credential
    /// suggestions shut; answers whether all were trusted, or nil when the
    /// engine refused the first.
    private func deliver(_ inputs: [EnginePageInput], to page: BrowserPage) async -> Bool? {
        await page.whileAgentActs { () async -> Bool? in
            var trusted = true
            for (index, input) in inputs.enumerated() {
                guard let delivered = await page.enginePage.deliver(input, timeout: Self.inputTimeout),
                    delivered.delivered
                else { return index == 0 ? nil : trusted }
                trusted = trusted && delivered.trusted
            }
            return trusted
        }
    }

    /// `keys`, space-separated key names each with optional modifiers such
    /// as `Shift+Tab`, as the engine's key presses; nil when one names a key
    /// Ohm doesn't know.
    private static func presses(_ keys: String) -> [EnginePageInput]? {
        var presses: [EnginePageInput] = []
        for token in keys.split(whereSeparator: \.isWhitespace) {
            var parts = token.split(separator: "+", omittingEmptySubsequences: false).map(String.init)
            // "Control++" presses Control and the plus key.
            if token.hasSuffix("++") { parts = parts.dropLast(2) + ["+"] }
            guard let name = parts.popLast(), let key = BrowserAgentKey.named(name) else { return nil }
            var modifiers: KeyModifiers = []
            for modifier in parts {
                switch modifier.lowercased() {
                case "shift": modifiers.insert(.shift)
                case "control", "ctrl": modifiers.insert(.control)
                case "alt", "option": modifiers.insert(.option)
                case "meta", "cmd", "command": modifiers.insert(.command)
                default: return nil
                }
            }
            presses.append(.press(key.pageKey, modifiers: modifiers))
        }
        return presses.isEmpty ? nil : presses
    }

    // MARK: - Actions - Reach

    private var browser: BrowserStore { application.browser }
    private var core: OhmKernel { browser.core }

    /// The person's own Spaces that aren't locked, in which Ask may work.
    private func spaces() -> [SpaceModel] {
        core.state.workspaces.values.filter(\.kind.keepsAppPreferences)
            .flatMap(\.spaces.models)
            .filter { !application.spaceAccess.isLocked($0) }
    }

    private func locate(_ tabID: UUID) -> (SpaceModel, TabStateModel)? {
        for space in spaces() {
            if let tab = space.tabs.model(tabID), tab.nativeView == nil { return (space, tab) }
        }
        return nil
    }

    /// Tab `tabID`'s live page, loaded for Ask when no window shows it, which
    /// renders and keeps its console and network for Ask this turn, and shows
    /// Ohm's agent badge when it may.
    private func page(_ tabID: UUID) throws -> BrowserPage {
        guard let (space, tab) = locate(tabID), let page = application.pages.agentPage(for: tab, in: space) else {
            throw BrowserBridgeError.tabNotFound(tabID)
        }
        guard page.live.url.map({ URL(string: $0)?.webScheme != nil || $0 == "about:blank" }) ?? true else {
            throw BrowserBridgeError.scriptError("Ask works only on web pages.")
        }
        try showBadge(on: tabID)
        let enginePage = page.enginePage
        if held[tabID] != enginePage.id,
            enginePage.holdRendering(
                true, size: NSApp.mainWindow?.contentLayoutRect.size ?? CGSize(width: 1280, height: 800))
        {
            held[tabID] = enginePage.id
        }
        if observed[tabID] != enginePage.id, enginePage.observeActivity(true) {
            observed[tabID] = enginePage.id
            consoleRead[tabID] = nil
            networkRead[tabID] = nil
            installNetworkTap(on: page)
        }
        return page
    }

    /// Installs the page-world network tap `networkTap` reads in WebKit page
    /// `page` once Ask works on it: from each next document's start, and in
    /// the document it shows now. It stays for the page's life, as the
    /// activity observer does. Never in a private page, nor in a popup, whose
    /// content controller is its opener's.
    private func installNetworkTap(on page: BrowserPage) {
        guard let webKitPage = page.webKitEnginePage, !webKitPage.isPrivate, webKitPage.ownsUserContentController
        else { return }
        let source = NetworkTapScript.installScript()
        let controller = webKitPage.webView.configuration.userContentController
        guard !controller.userScripts.contains(where: { $0.source == source }) else { return }
        controller.addUserScript(
            WKUserScript(source: source, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .page))
        webKitPage.webView.evaluateJavaScript(source, in: nil, in: .page) { _ in }
    }

    private func agentEnginePage(_ tabID: UUID) -> EnginePage? {
        application.pages.residentPage(ofTab: tabID)?.enginePage
    }

    /// Shows Ohm's agent badge on tab `tabID` while Ask works on it, once
    /// the person lets agents use Ohm; Ask is this app's own agent, so it
    /// needs no other approval. Throws when the person stopped Ask there.
    private func showBadge(on tabID: UUID) throws {
        if let agentSessionID {
            let session = core.state.agentSessions.first { $0.sessionID == agentSessionID }
            if badged.contains(tabID), session?.tabIDs.contains(tabID) != true {
                onPersonStopped?()
                throw BrowserBridgeError.scriptError("The person stopped Ask on this tab.")
            }
            guard session != nil else { return }
        } else {
            guard core.state.agentPreferences.isOn, let session = beginAgentSession() else { return }
            agentSessionID = session
        }
        guard !badged.contains(tabID), let agentSessionID,
            (try? core.send(ClaimAgentTab(sessionID: agentSessionID, tabID: tabID))) != nil
        else { return }
        badged.insert(tabID)
    }

    private func beginAgentSession() -> UUID? {
        guard let path = Bundle.main.executablePath else { return nil }
        let identity = AgentIdentity(teamID: nil, signingID: nil, path: path, client: nil)
        let name = String(localized: "Ask")
        let sessionID = UUID()
        do {
            _ = try core.send(BeginAgentSession(sessionID: sessionID, identity: identity, name: name))
        } catch .agentNotApproved {
            guard (try? core.send(ApproveAgent(agent: ApprovedAgent(identity: identity, name: name)))) != nil,
                (try? core.send(BeginAgentSession(sessionID: sessionID, identity: identity, name: name))) != nil
            else { return nil }
        } catch {
            return nil
        }
        return sessionID
    }

    private func probe(_ page: BrowserPage, world: PageScriptWorld = .agent, timeout: Duration = scriptTimeout)
        -> OhmPageProbeExecutor
    {
        OhmPageProbeExecutor(page: OhmEnginePageScripts(page: page.enginePage, timeout: timeout, world: world))
    }

    /// Waits until `page` shows a document and stops loading, for up to
    /// `timeout`. Polls at 10 ms and exits early once a committed page is
    /// interactive/complete so trailing analytics/ad pixels never stall agents.
    private func settle(_ page: BrowserPage, timeout: Duration = loadTimeout) async {
        let deadline = ContinuousClock.now + timeout
        var committedSince: ContinuousClock.Instant?
        var lastReadyCheck: ContinuousClock.Instant?
        while page.committedNavigationCount == 0 || page.live.isLoading || page.live.pendingURL != nil,
            ContinuousClock.now < deadline, !Task.isCancelled
        {
            let now = ContinuousClock.now
            if page.committedNavigationCount > 0 && page.live.pendingURL == nil {
                if let since = committedSince {
                    if now - since >= .milliseconds(350),
                       lastReadyCheck.map({ now - $0 >= .milliseconds(150) }) ?? true
                    {
                        lastReadyCheck = now
                        if let rs = try? await probe(page, timeout: .milliseconds(300)).evaluate("document.readyState"),
                           rs == "complete" || rs == "interactive"
                        {
                            break
                        }
                    }
                } else {
                    committedSince = now
                }
            } else {
                committedSince = nil
            }
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    private func forget(_ tabID: UUID) {
        refs[tabID] = nil
        trees[tabID] = nil
    }

    private func summary(of tab: TabStateModel, in space: SpaceModel, activeID: UUID?) -> AgentTabSummary {
        AgentTabSummary(
            id: tab.id, title: tab.displayTitle, urlString: tab.url ?? "", isActive: tab.id == activeID,
            spaceID: space.id, spaceName: space.settings.name, isPinned: tab.placement == .pinned,
            customTitle: tab.customTitle, isAgentTab: badged.contains(tab.id))
    }

    // MARK: - Actions - Parsing

    /// The probe action `name` asks for; a name it doesn't know, such as
    /// submit, clicks.
    private static func action(_ name: String, text: String?, clearFirst: Bool) -> PageActionKind {
        let text = text ?? ""
        switch name.lowercased() {
        case "press" where !text.trimmingCharacters(in: .whitespaces).isEmpty: return .press(keys: text)
        case "type": return .type(text: text, clearFirst: clearFirst)
        case "select": return .select(value: text)
        case "focus": return .focus
        case "hover": return .hover
        case "upload":
            let file = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: String]
            return .upload(
                fileName: file?["fileName"] ?? "document.txt", content: file?["content"] ?? text,
                mimeType: file?["mimeType"] ?? "text/plain")
        case "scroll":
            switch text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            case "bottom", "end": return .scroll(deltaX: 0, deltaY: 100_000)
            case "top", "start": return .scroll(deltaX: 0, deltaY: -100_000)
            case "up": return .scroll(deltaX: 0, deltaY: -400)
            case let amount: return .scroll(deltaX: 0, deltaY: Double(amount) ?? 400)
            }
        default: return .click
        }
    }

    private static func level(_ level: PageConsoleLevel) -> AgentConsoleLevel {
        switch level {
        case .debug: .debug
        case .log: .log
        case .info: .info
        case .warning: .warn
        case .error: .error
        }
    }

    /// What the focused element takes: an input's type, `text` for a text
    /// area, an editable element or a frame, or `none`.
    private static let focusedFieldScript = """
        (() => {
          const el = document.activeElement;
          if (!el || el === document.body) return 'none';
          if (el.isContentEditable) return 'contenteditable';
          if (el.tagName === 'IFRAME') return 'iframe';
          if (el.tagName === 'INPUT') return (el.type || 'text').toLowerCase();
          return el.tagName === 'TEXTAREA' ? 'textarea' : 'none';
        })()
        """

    /// Fetches `url` from the page with its cookies and answers the file as
    /// base64, with its status, type, final address and disposition.
    private static func fetchScript(_ url: URL, maxBytes: Int) -> String {
        let address =
            (try? JSONSerialization.data(withJSONObject: [url.absoluteString]))
            .map { String(decoding: $0, as: UTF8.self) } ?? "[\"\"]"
        return """
            (async () => {
              const [url] = \(address);
              let response;
              try {
                response = await fetch(url, { credentials: 'include' });
              } catch (_) {
                response = await fetch(url, { credentials: 'same-origin' });
              }
              const blob = await response.blob();
              if (blob.size > \(maxBytes)) return { error: 'The file is over \(maxBytes / 1_000_000) MB.' };
              const bytes = new Uint8Array(await blob.arrayBuffer());
              let binary = '';
              for (let i = 0; i < bytes.length; i += 0x8000) {
                binary += String.fromCharCode.apply(null, bytes.subarray(i, i + 0x8000));
              }
              return {
                status: response.status, url: response.url || url, base64: btoa(binary),
                type: response.headers.get('content-type'),
                disposition: response.headers.get('content-disposition')
              };
            })()
            """
    }

    /// The file name a `Content-Disposition` header suggests.
    private static func fileName(inDisposition disposition: String) -> String? {
        for part in disposition.split(separator: ";").map({ $0.trimmingCharacters(in: .whitespaces) }) {
            if part.lowercased().hasPrefix("filename*="), let quote = part.range(of: "''") {
                return String(part[quote.upperBound...]).removingPercentEncoding
            }
        }
        for part in disposition.split(separator: ";").map({ $0.trimmingCharacters(in: .whitespaces) })
        where part.lowercased().hasPrefix("filename=") {
            return part.dropFirst("filename=".count).trimmingCharacters(in: CharacterSet(charactersIn: "\""))
        }
        return nil
    }

    // MARK: - Actions - Annotation

    /// `png` with each element of `overlays` boxed and labelled with its
    /// ref, never its value; `viewport` is the page's size in CSS pixels.
    private static func annotate(_ png: Data, with overlays: [AnnotatedOverlayDescriptor], viewport: CGSize) -> Data? {
        guard let base = NSBitmapImageRep(data: png), let cgImage = base.cgImage, viewport.width > 0,
            let bitmap = NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: cgImage.width, pixelsHigh: cgImage.height, bitsPerSample: 8,
                samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0,
                bitsPerPixel: 0),
            let context = NSGraphicsContext(bitmapImageRep: bitmap)
        else { return nil }
        let size = CGSize(width: cgImage.width, height: cgImage.height)
        let scale = size.width / viewport.width
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = context
        context.cgContext.draw(cgImage, in: CGRect(origin: .zero, size: size))
        let accent = NSColor.controlAccentColor
        let font = NSFont.monospacedSystemFont(ofSize: 11 * scale, weight: .bold)
        for overlay in overlays {
            let box = CGRect(
                x: overlay.rect.minX * scale, y: size.height - overlay.rect.maxY * scale,
                width: overlay.rect.width * scale, height: overlay.rect.height * scale)
            guard box.width > 1, box.height > 1 else { continue }
            accent.setStroke()
            let outline = NSBezierPath(roundedRect: box, xRadius: 3 * scale, yRadius: 3 * scale)
            outline.lineWidth = 2 * scale
            outline.stroke()
            let label = NSAttributedString(
                string: overlay.shortRef, attributes: [.font: font, .foregroundColor: NSColor.white])
            let labelSize = label.size()
            let tag = CGRect(
                x: box.minX, y: min(box.maxY, size.height - labelSize.height - 2 * scale),
                width: labelSize.width + 6 * scale, height: labelSize.height + 2 * scale)
            accent.setFill()
            NSBezierPath(roundedRect: tag, xRadius: 2 * scale, yRadius: 2 * scale).fill()
            label.draw(at: CGPoint(x: tag.minX + 3 * scale, y: tag.minY + scale))
        }
        return bitmap.representation(using: .png, properties: [:])
    }
}

/// Runs Ohm's probes in a page's agent world, or its own world when asked,
/// through Ohm's engine, so they work the same on WebKit and Chromium.
@MainActor
struct OhmEnginePageScripts: OhmPageScriptRunning {
    let page: EnginePage
    let timeout: Duration
    var world: PageScriptWorld = .agent

    func runProbe(_ body: String) async throws -> Any? {
        guard let evaluated = await page.evaluate(body, in: world, timeout: timeout) else {
            throw OhmPageScriptFailure(message: "The page didn’t answer in time.")
        }
        if let error = evaluated.error { throw OhmPageScriptFailure(message: error) }
        guard let json = evaluated.json else { return nil }
        return try? JSONSerialization.jsonObject(with: Data(json.utf8), options: .fragmentsAllowed)
    }
}
