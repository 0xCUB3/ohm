import Foundation
import OhmCore
import OhmMemory
import OhmPageProbe

public struct AgentTabSummary: Sendable, Codable, Identifiable, Hashable {
    public let id: UUID
    public let title: String
    public let urlString: String
    public let isPrivate: Bool
    public let isActive: Bool
    public let isBackground: Bool
    public let engine: BrowserEngine
    public let spaceID: UUID?
    public let spaceName: String?
    /// `leading` or `trailing` when the tab is in a split view.
    public let splitSide: String?
    public let isPinned: Bool
    public let isMuted: Bool
    public let isPlayingAudio: Bool
    public let customTitle: String?
    /// Opened by an agent (background agent tab or agent-attached tab).
    public let isAgentTab: Bool

    public init(
        id: UUID,
        title: String,
        urlString: String,
        isPrivate: Bool = false,
        isActive: Bool = false,
        isBackground: Bool = false,
        engine: BrowserEngine = .webkit,
        spaceID: UUID? = nil,
        spaceName: String? = nil,
        splitSide: String? = nil,
        isPinned: Bool = false,
        isMuted: Bool = false,
        isPlayingAudio: Bool = false,
        customTitle: String? = nil,
        isAgentTab: Bool = false
    ) {
        self.id = id
        self.title = title
        self.urlString = urlString
        self.isPrivate = isPrivate
        self.isActive = isActive
        self.isBackground = isBackground
        self.engine = engine
        self.spaceID = spaceID
        self.spaceName = spaceName
        self.splitSide = splitSide
        self.isPinned = isPinned
        self.isMuted = isMuted
        self.isPlayingAudio = isPlayingAudio
        self.customTitle = customTitle
        self.isAgentTab = isAgentTab
    }

    private enum CodingKeys: String, CodingKey {
        case id, title, urlString, isPrivate, isActive, isBackground, engine
        case spaceID, spaceName, splitSide, isPinned, isMuted, isPlayingAudio, customTitle, isAgentTab
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(UUID.self, forKey: .id)
        self.title = try c.decode(String.self, forKey: .title)
        self.urlString = try c.decode(String.self, forKey: .urlString)
        self.isPrivate = try c.decodeIfPresent(Bool.self, forKey: .isPrivate) ?? false
        self.isActive = try c.decodeIfPresent(Bool.self, forKey: .isActive) ?? false
        self.isBackground = try c.decodeIfPresent(Bool.self, forKey: .isBackground) ?? false
        self.engine = try c.decodeIfPresent(BrowserEngine.self, forKey: .engine) ?? .webkit
        self.spaceID = try c.decodeIfPresent(UUID.self, forKey: .spaceID)
        self.spaceName = try c.decodeIfPresent(String.self, forKey: .spaceName)
        self.splitSide = try c.decodeIfPresent(String.self, forKey: .splitSide)
        self.isPinned = try c.decodeIfPresent(Bool.self, forKey: .isPinned) ?? false
        self.isMuted = try c.decodeIfPresent(Bool.self, forKey: .isMuted) ?? false
        self.isPlayingAudio = try c.decodeIfPresent(Bool.self, forKey: .isPlayingAudio) ?? false
        self.customTitle = try c.decodeIfPresent(String.self, forKey: .customTitle)
        self.isAgentTab = try c.decodeIfPresent(Bool.self, forKey: .isAgentTab) ?? false
    }

    /// The newer fields are written only when set, so tab lists stay compact for models.
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(title, forKey: .title)
        try c.encode(urlString, forKey: .urlString)
        try c.encode(isPrivate, forKey: .isPrivate)
        try c.encode(isActive, forKey: .isActive)
        try c.encode(isBackground, forKey: .isBackground)
        try c.encode(engine, forKey: .engine)
        try c.encodeIfPresent(spaceID, forKey: .spaceID)
        try c.encodeIfPresent(spaceName, forKey: .spaceName)
        try c.encodeIfPresent(splitSide, forKey: .splitSide)
        try c.encodeIfPresent(customTitle, forKey: .customTitle)
        for (flag, key) in [(isPinned, CodingKeys.isPinned), (isMuted, .isMuted), (isPlayingAudio, .isPlayingAudio), (isAgentTab, .isAgentTab)] where flag {
            try c.encode(true, forKey: key)
        }
    }

    /// A copy marked as a background agent tab, keeping every other field.
    func asBackgroundAgentTab() -> AgentTabSummary {
        AgentTabSummary(
            id: id, title: title, urlString: urlString, isPrivate: isPrivate, isActive: false, isBackground: true,
            engine: engine, spaceID: spaceID, spaceName: spaceName, splitSide: splitSide, isPinned: isPinned,
            isMuted: isMuted, isPlayingAudio: isPlayingAudio, customTitle: customTitle, isAgentTab: true
        )
    }
}

public struct AgentSpaceSummary: Sendable, Codable, Identifiable, Hashable {
    public let id: UUID
    public let name: String
    public let isActive: Bool
    public let tabCount: Int

    public init(
        id: UUID,
        name: String,
        isActive: Bool = false,
        tabCount: Int = 0
    ) {
        self.id = id
        self.name = name
        self.isActive = isActive
        self.tabCount = tabCount
    }
}

public struct AgentSnapshotResult: Sendable, Codable, Hashable {
    public let tree: String
    public let diff: String
    public let generation: Int
    public let url: String
    public let title: String
    public let refsCount: Int
    public let refs: [PageRef]

    public init(
        tree: String,
        diff: String,
        generation: Int,
        url: String,
        title: String,
        refsCount: Int,
        refs: [PageRef] = []
    ) {
        self.tree = tree
        self.diff = diff
        self.generation = generation
        self.url = url
        self.title = title
        self.refsCount = refsCount
        self.refs = refs
    }

    public init(snapshot: PageSnapshot) {
        self.tree = snapshot.tree
        self.diff = snapshot.diff
        self.generation = snapshot.generation
        self.url = snapshot.url
        self.title = snapshot.title
        self.refsCount = snapshot.refs.count
        self.refs = snapshot.refs
    }

    public var pageSnapshot: PageSnapshot {
        PageSnapshot(
            generation: generation,
            url: url,
            title: title,
            origin: ProbeScript.originString(for: URL(string: url)) ?? "",
            tree: tree,
            diff: diff,
            refs: refs,
            truncated: false
        )
    }

    public var annotatedOverlays: [AnnotatedOverlayDescriptor] {
        pageSnapshot.annotatedOverlays
    }

    private enum CodingKeys: String, CodingKey {
        case tree, diff, generation, url, title, refsCount, refs
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.tree = try c.decode(String.self, forKey: .tree)
        self.diff = try c.decode(String.self, forKey: .diff)
        self.generation = try c.decode(Int.self, forKey: .generation)
        self.url = try c.decode(String.self, forKey: .url)
        self.title = try c.decode(String.self, forKey: .title)
        self.refsCount = try c.decode(Int.self, forKey: .refsCount)
        self.refs = try c.decodeIfPresent([PageRef].self, forKey: .refs) ?? []
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(tree)
        hasher.combine(diff)
        hasher.combine(generation)
        hasher.combine(url)
        hasher.combine(title)
        hasher.combine(refsCount)
        hasher.combine(refs.map(\.raw))
    }
}

public struct AgentPageLink: Sendable, Codable, Hashable {
    public let text: String
    public let url: String

    public init(text: String, url: String) {
        self.text = text
        self.url = url
    }
}

public struct AgentPageReadResult: Sendable, Codable, Hashable {
    public let title: String
    public let url: String
    public let paragraphs: [String]
    public let links: [AgentPageLink]

    public init(title: String, url: String, paragraphs: [String], links: [AgentPageLink]) {
        self.title = title
        self.url = url
        self.paragraphs = paragraphs
        self.links = links
    }
}

public struct AgentActResult: Sendable, Codable, Hashable {
    public let ok: Bool
    public let ref: String
    public let action: String
    public let detail: String

    public init(ok: Bool, ref: String, action: String, detail: String = "") {
        self.ok = ok
        self.ref = ref
        self.action = action
        self.detail = detail
    }
}

public struct AgentOCRResult: Sendable, Codable, Hashable {
    public let text: String?
    public let wordCount: Int

    public init(text: String?, wordCount: Int? = nil) {
        self.text = text
        self.wordCount = wordCount ?? (text.map { $0.split(whereSeparator: { $0 == " " || $0 == "\n" }).filter { !$0.isEmpty }.count } ?? 0)
    }
}

public enum AgentConsoleLevel: String, Sendable, Codable, Hashable, CaseIterable {
    case debug, log, info, warn, error
}

/// One recent `console.*` message (or uncaught error) from a tab.
public struct AgentConsoleEntry: Sendable, Codable, Hashable {
    public let level: AgentConsoleLevel
    public let message: String
    /// `url:line:column` when known.
    public let source: String?
    /// Milliseconds since 1970.
    public let timestampMs: Double

    public init(level: AgentConsoleLevel, message: String, source: String? = nil, timestampMs: Double = Date().timeIntervalSince1970 * 1000) {
        self.level = level
        self.message = message
        self.source = source
        self.timestampMs = timestampMs
    }
}

/// Metadata of one recent network request from a tab (never bodies or headers).
public struct AgentNetworkEntry: Sendable, Codable, Hashable {
    public let method: String
    public let url: String
    /// HTTP status, nil while pending or when the request failed before a response.
    public let status: Int?
    /// `document`, `fetch`, `xhr`, `script`, `stylesheet`, `image`, ...
    public let resourceType: String?
    public let mimeType: String?
    public let durationMs: Double?
    public let transferSize: Int?
    /// Set when the request failed (`net::ERR_CONNECTION_REFUSED`, CORS, ...).
    public let errorText: String?
    public let timestampMs: Double

    public init(
        method: String,
        url: String,
        status: Int? = nil,
        resourceType: String? = nil,
        mimeType: String? = nil,
        durationMs: Double? = nil,
        transferSize: Int? = nil,
        errorText: String? = nil,
        timestampMs: Double = Date().timeIntervalSince1970 * 1000
    ) {
        self.method = method
        self.url = url
        self.status = status
        self.resourceType = resourceType
        self.mimeType = mimeType
        self.durationMs = durationMs
        self.transferSize = transferSize
        self.errorText = errorText
        self.timestampMs = timestampMs
    }
}

public enum AgentSplitAction: String, Sendable, Codable, Hashable, CaseIterable {
    case open, close, swap, equalize
    case setRatio = "set_ratio"
}

public enum AgentSplitSide: String, Sendable, Codable, Hashable, CaseIterable {
    case leading, trailing
}

/// A validated `browser_split` request. Tab ids are already checked to be non-private and in the agent's scope.
public struct AgentSplitRequest: Sendable, Equatable {
    public let action: AgentSplitAction
    public let tabID: UUID?
    public let url: URL?
    public let side: AgentSplitSide?
    /// Leading pane fraction, clamped to 0.2...0.8.
    public let ratio: Double?

    public init(action: AgentSplitAction, tabID: UUID? = nil, url: URL? = nil, side: AgentSplitSide? = nil, ratio: Double? = nil) {
        self.action = action
        self.tabID = tabID
        self.url = url
        self.side = side
        self.ratio = ratio
    }
}

public struct AgentSplitState: Sendable, Codable, Hashable {
    public let isSplit: Bool
    public let leadingTabID: UUID?
    public let trailingTabID: UUID?
    public let ratio: Double?
    /// The tab `open` created for `url`, so the agent can drive it.
    public let openedTabID: UUID?
    public let detail: String

    public init(isSplit: Bool, leadingTabID: UUID? = nil, trailingTabID: UUID? = nil, ratio: Double? = nil, openedTabID: UUID? = nil, detail: String = "") {
        self.isSplit = isSplit
        self.leadingTabID = leadingTabID
        self.trailingTabID = trailingTabID
        self.ratio = ratio
        self.openedTabID = openedTabID
        self.detail = detail
    }
}

public enum AgentSpaceAction: String, Sendable, Codable, Hashable, CaseIterable {
    case list, `switch`, create
    case moveTab = "move_tab"
}

/// A validated `browser_space` request (`list` never reaches the bridge). `spaceID` is always a non-private Space
/// from `listSpaces()`; `create` must make a regular (non-private) Space.
public struct AgentSpaceRequest: Sendable, Equatable {
    public let action: AgentSpaceAction
    public let spaceID: UUID?
    public let name: String?
    public let tabID: UUID?
    /// Switch to the Space after `create` / `move_tab`.
    public let select: Bool

    public init(action: AgentSpaceAction, spaceID: UUID? = nil, name: String? = nil, tabID: UUID? = nil, select: Bool = false) {
        self.action = action
        self.spaceID = spaceID
        self.name = name
        self.tabID = tabID
        self.select = select
    }
}

public struct AgentSpaceActionResult: Sendable, Codable, Hashable {
    public let ok: Bool
    public let space: AgentSpaceSummary?
    public let tabID: UUID?
    public let detail: String

    public init(ok: Bool, space: AgentSpaceSummary? = nil, tabID: UUID? = nil, detail: String = "") {
        self.ok = ok
        self.space = space
        self.tabID = tabID
        self.detail = detail
    }
}

/// The element a person clicked in Ohm for `browser_pick`.
public struct AgentPickedElement: Sendable, Codable, Hashable {
    /// Snapshot ref (`eN`) usable with `browser_act` in the current generation, when the element has one.
    public let ref: String?
    /// A unique CSS selector for the element.
    public let selector: String
    public let role: String?
    public let name: String?
    public let tagName: String
    public let text: String
    public let url: String

    public init(ref: String? = nil, selector: String, role: String? = nil, name: String? = nil, tagName: String, text: String = "", url: String = "") {
        self.ref = ref
        self.selector = selector
        self.role = role
        self.name = name
        self.tagName = tagName
        self.text = text
        self.url = url
    }
}

/// One page from the person's browser history, for `history_search`.
public struct AgentHistoryEntry: Sendable, Codable, Hashable {
    public let url: String
    public let title: String
    public let spaceName: String?
    /// ISO 8601.
    public let lastVisitedAt: String

    public init(url: String, title: String, spaceName: String? = nil, lastVisitedAt: String) {
        self.url = url
        self.title = title
        self.spaceName = spaceName
        self.lastVisitedAt = lastVisitedAt
    }
}

/// What `browser_download` fetched with a tab's own cookies.
public struct AgentFetchedResource: Sendable, Hashable {
    public let data: Data
    public let status: Int
    public let mimeType: String?
    /// The address after redirects.
    public let finalURL: String
    /// The name the server suggested in `Content-Disposition`, if any.
    public let suggestedFileName: String?

    public init(data: Data, status: Int, mimeType: String?, finalURL: String, suggestedFileName: String? = nil) {
        self.data = data
        self.status = status
        self.mimeType = mimeType
        self.finalURL = finalURL
        self.suggestedFileName = suggestedFileName
    }
}

public enum BrowserBridgeError: Error, Sendable, Equatable {
    case tabNotFound(UUID)
    case noActiveTab
    case unsupportedAction(String)
    case navigationFailed(String)
    case scriptError(String)
}

/// Bridge protocol implemented by `Apps/OhmMac` (and test doubles) to expose live browser tabs to agents.
public protocol OhmBrowserBridge: Sendable {
    func listTabs(includePrivate: Bool) async -> [AgentTabSummary]
    func activeTabID() async -> UUID?
    func openTab(url: URL, background: Bool) async throws -> AgentTabSummary
    func openBackgroundTab(url: URL) async throws -> AgentTabSummary
    func bringBackgroundTabToFront(id: UUID) async -> Bool
    func closeTab(id: UUID) async -> Bool
    func focusTab(id: UUID) async -> Bool
    func switchEngine(tabID: UUID, compatibility: Bool) async -> Bool
    func navigate(tabID: UUID, action: String, url: URL?) async throws -> AgentTabSummary
    func snapshot(tabID: UUID, interactiveOnly: Bool, showHidden: Bool, selector: String?) async throws -> AgentSnapshotResult
    func snapshot(tabID: UUID, interactiveOnly: Bool, showHidden: Bool, selector: String?, rootRef: String?) async throws -> AgentSnapshotResult
    func readPage(tabID: UUID) async throws -> AgentPageReadResult
    func act(tabID: UUID, ref: String, action: String, text: String?) async throws -> AgentActResult
    func act(tabID: UUID, ref: String, action: String, text: String?, clearFirst: Bool) async throws -> AgentActResult
    /// Called after a click/press/submit settle; returns once an in-flight navigation finishes or `timeoutMs` elapses.
    func waitForNavigationSettle(tabID: UUID, timeoutMs: Int) async
    func clickAtPoint(tabID: UUID, x: Double, y: Double) async throws -> AgentActResult
    func dragPoint(tabID: UUID, fromX: Double, fromY: Double, toX: Double, toY: Double, steps: Int) async throws -> AgentActResult
    func recognizeText(tabID: UUID, cssRect: CGRect?) async throws -> AgentOCRResult
    func detectChallenge(tabID: UUID) async throws -> ChallengeDescriptor?
    func screenshot(tabID: UUID, annotated: Bool) async throws -> Data
    /// `fullPage` captures the whole document rather than the viewport.
    func screenshot(tabID: UUID, annotated: Bool, fullPage: Bool) async throws -> Data
    func exportPDF(tabID: UUID) async throws -> Data
    func setViewportSize(tabID: UUID, width: Int, height: Int) async throws -> Bool
    func waitForSelector(tabID: UUID, selector: String, timeoutMs: Int) async throws -> Bool
    func evaluateReadOnly(tabID: UUID, expression: String) async throws -> String
    func listSpaces() async -> [AgentSpaceSummary]
    func listWebMCPTools(tabID: UUID) async throws -> [WebMCPToolDescriptor]
    func callWebMCPTool(tabID: UUID, name: String, argumentsJSON: String) async throws -> WebMCPCallResult
    func performBrowserControl(action: String, params: [String: String]) async throws -> String
    /// Free-form JavaScript for `browser_evaluate`; the dispatcher has already applied the origin and Private Space policy.
    func evaluateScript(tabID: UUID, expression: String) async throws -> String
    /// `inPageWorld` runs the script among the page's own scripts, which editors such as CodeMirror need, rather than
    /// in the isolated agent world.
    func evaluateScript(tabID: UUID, expression: String, inPageWorld: Bool) async throws -> String
    /// Fetches `url` from the tab's page with its cookies, up to `maxBytes`.
    func fetchWithCookies(tabID: UUID, url: URL, maxBytes: Int) async throws -> AgentFetchedResource
    /// Newest-first pages from the person's history whose address or title holds every word of `query`, on `domain`
    /// or its subdomains when given. Never includes Private Spaces.
    func searchHistory(query: String, domain: String?, limit: Int) async throws -> [AgentHistoryEntry]
    /// `memory_recall`'s source-local lists from the browser's own stores (`.browserHistory`, `.askTurn`), best first,
    /// holding only what `access` may see: its own unlocked Space, never a Private, locked or other Space.
    func recall(query: String, sources: Set<RecallHit.Source>, access: MemoryAccessContext, limit: Int) async
        -> [[RecallHit]]
    /// Newest-last console entries; `level` nil means all levels. `clear` empties the buffer after reading.
    func consoleEntries(tabID: UUID, level: AgentConsoleLevel?, limit: Int, clear: Bool) async throws -> [AgentConsoleEntry]
    /// Newest-last request metadata matching the filters. `clear` empties the buffer after reading.
    func networkEntries(tabID: UUID, statusMin: Int?, urlContains: String?, limit: Int, clear: Bool) async throws -> [AgentNetworkEntry]
    /// Newest-last redacted JSON/GraphQL response bodies captured by the page-world `NetworkTapScript` tap, newer than
    /// `sinceMs` (page clock) and whose URL contains `urlContains`. Empty when the tab has no tap installed.
    func networkTap(tabID: UUID, sinceMs: Double?, urlContains: String?) async throws -> [NetworkTapEntry]
    func manageSplit(_ request: AgentSplitRequest) async throws -> AgentSplitState
    func manageSpace(_ request: AgentSpaceRequest) async throws -> AgentSpaceActionResult
    /// Lets a person click one element in the tab; nil when they cancel (Esc) or `timeoutSeconds` passes.
    func pickElement(tabID: UUID, prompt: String?, timeoutSeconds: Int) async throws -> AgentPickedElement?
}

public extension OhmBrowserBridge {
    func performBrowserControl(action: String, params: [String: String]) async throws -> String {
        _ = params
        return OhmJSON.string(["ok": false, "error": "Browser control action '\(action)' is unavailable in this environment."])
    }

    func evaluateScript(tabID: UUID, expression: String) async throws -> String {
        throw BrowserBridgeError.unsupportedAction("evaluateScript")
    }

    func evaluateScript(tabID: UUID, expression: String, inPageWorld: Bool) async throws -> String {
        guard !inPageWorld else { throw BrowserBridgeError.unsupportedAction("evaluateScript(world: page)") }
        return try await evaluateScript(tabID: tabID, expression: expression)
    }

    func fetchWithCookies(tabID: UUID, url: URL, maxBytes: Int) async throws -> AgentFetchedResource {
        throw BrowserBridgeError.unsupportedAction("fetchWithCookies")
    }

    func searchHistory(query: String, domain: String?, limit: Int) async throws -> [AgentHistoryEntry] {
        throw BrowserBridgeError.unsupportedAction("searchHistory")
    }

    func recall(query: String, sources: Set<RecallHit.Source>, access: MemoryAccessContext, limit: Int) async
        -> [[RecallHit]]
    {
        []
    }

    func screenshot(tabID: UUID, annotated: Bool, fullPage: Bool) async throws -> Data {
        try await screenshot(tabID: tabID, annotated: annotated)
    }

    func consoleEntries(tabID: UUID, level: AgentConsoleLevel?, limit: Int, clear: Bool) async throws -> [AgentConsoleEntry] {
        throw BrowserBridgeError.unsupportedAction("consoleEntries")
    }

    func networkEntries(tabID: UUID, statusMin: Int?, urlContains: String?, limit: Int, clear: Bool) async throws -> [AgentNetworkEntry] {
        throw BrowserBridgeError.unsupportedAction("networkEntries")
    }

    func networkTap(tabID: UUID, sinceMs: Double?, urlContains: String?) async throws -> [NetworkTapEntry] {
        []
    }

    func manageSplit(_ request: AgentSplitRequest) async throws -> AgentSplitState {
        throw BrowserBridgeError.unsupportedAction("manageSplit(\(request.action.rawValue))")
    }

    func manageSpace(_ request: AgentSpaceRequest) async throws -> AgentSpaceActionResult {
        throw BrowserBridgeError.unsupportedAction("manageSpace(\(request.action.rawValue))")
    }

    func pickElement(tabID: UUID, prompt: String?, timeoutSeconds: Int) async throws -> AgentPickedElement? {
        throw BrowserBridgeError.unsupportedAction("pickElement")
    }

    func openBackgroundTab(url: URL) async throws -> AgentTabSummary {
        try await openTab(url: url, background: true).asBackgroundAgentTab()
    }

    func bringBackgroundTabToFront(id: UUID) async -> Bool {
        await focusTab(id: id)
    }

    func navigate(tabID: UUID, action: String, url: URL?) async throws -> AgentTabSummary {
        throw BrowserBridgeError.unsupportedAction("navigate(\(action))")
    }

    func snapshot(tabID: UUID, interactiveOnly: Bool, showHidden: Bool, selector: String?, rootRef: String?) async throws -> AgentSnapshotResult {
        try await snapshot(tabID: tabID, interactiveOnly: interactiveOnly, showHidden: showHidden, selector: selector)
    }

    func act(tabID: UUID, ref: String, action: String, text: String?, clearFirst: Bool) async throws -> AgentActResult {
        try await act(tabID: tabID, ref: ref, action: action, text: text)
    }

    func waitForNavigationSettle(tabID: UUID, timeoutMs: Int) async {}

    func clickAtPoint(tabID: UUID, x: Double, y: Double) async throws -> AgentActResult {
        throw BrowserBridgeError.unsupportedAction("clickAtPoint")
    }

    func dragPoint(
        tabID: UUID,
        fromX: Double,
        fromY: Double,
        toX: Double,
        toY: Double,
        steps: Int
    ) async throws -> AgentActResult {
        throw BrowserBridgeError.unsupportedAction("dragPoint")
    }

    /// Default OCR recognizes the full screenshot; `MacBrowserBridge` crops to the CSS rect.
    func recognizeText(tabID: UUID, cssRect: CGRect?) async throws -> AgentOCRResult {
        let data = try await screenshot(tabID: tabID, annotated: false)
        return AgentOCRResult(text: TextRecognizer.recognizeText(in: data))
    }

    /// Default detection scans the captured accessibility tree; `MacBrowserBridge` probes the live DOM.
    func detectChallenge(tabID: UUID) async throws -> ChallengeDescriptor? {
        let snap = try await snapshot(tabID: tabID, interactiveOnly: true, showHidden: false, selector: nil)
        return ProbeScript.detectChallenge(inTree: snap.tree)
    }

    func exportPDF(tabID: UUID) async throws -> Data {
        throw BrowserBridgeError.unsupportedAction("exportPDF")
    }

    func setViewportSize(tabID: UUID, width: Int, height: Int) async throws -> Bool {
        throw BrowserBridgeError.unsupportedAction("setViewportSize")
    }

    func waitForSelector(tabID: UUID, selector: String, timeoutMs: Int) async throws -> Bool {
        throw BrowserBridgeError.unsupportedAction("waitForSelector")
    }

    func listSpaces() async -> [AgentSpaceSummary] {
        []
    }

    func listWebMCPTools(tabID: UUID) async throws -> [WebMCPToolDescriptor] {
        []
    }

    func callWebMCPTool(tabID: UUID, name: String, argumentsJSON: String) async throws -> WebMCPCallResult {
        throw BrowserBridgeError.unsupportedAction("callWebMCPTool(\(name))")
    }
}
