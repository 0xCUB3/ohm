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
    /// Core-prepared Super Copy URL for sharing outside Ohm; nil for Private Spaces.
    public let copiedURLString: String?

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
        isAgentTab: Bool = false,
        copiedURLString: String? = nil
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
        self.copiedURLString = copiedURLString
    }

    private enum CodingKeys: String, CodingKey {
        case id, title, urlString, isPrivate, isActive, isBackground, engine
        case spaceID, spaceName, splitSide, isPinned, isMuted, isPlayingAudio, customTitle, isAgentTab
        case copiedURLString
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
        self.copiedURLString = try c.decodeIfPresent(String.self, forKey: .copiedURLString)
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
        try c.encodeIfPresent(copiedURLString, forKey: .copiedURLString)
        for (flag, key) in [
            (isPinned, CodingKeys.isPinned), (isMuted, .isMuted), (isPlayingAudio, .isPlayingAudio),
            (isAgentTab, .isAgentTab),
        ] where flag {
            try c.encode(true, forKey: key)
        }
    }

    /// A copy marked as a background agent tab, keeping every other field.
    func asBackgroundAgentTab() -> AgentTabSummary {
        AgentTabSummary(
            id: id, title: title, urlString: urlString, isPrivate: isPrivate, isActive: false, isBackground: true,
            engine: engine, spaceID: spaceID, spaceName: spaceName, splitSide: splitSide, isPinned: isPinned,
            isMuted: isMuted, isPlayingAudio: isPlayingAudio, customTitle: customTitle, isAgentTab: true,
            copiedURLString: copiedURLString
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
        self.wordCount =
            wordCount
            ?? (text.map { $0.split(whereSeparator: { $0 == " " || $0 == "\n" }).filter { !$0.isEmpty }.count } ?? 0)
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

    public init(
        level: AgentConsoleLevel, message: String, source: String? = nil,
        timestampMs: Double = Date().timeIntervalSince1970 * 1000
    ) {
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

    public init(
        action: AgentSplitAction, tabID: UUID? = nil, url: URL? = nil, side: AgentSplitSide? = nil, ratio: Double? = nil
    ) {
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

    public init(
        isSplit: Bool, leadingTabID: UUID? = nil, trailingTabID: UUID? = nil, ratio: Double? = nil,
        openedTabID: UUID? = nil, detail: String = ""
    ) {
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

    public init(
        action: AgentSpaceAction, spaceID: UUID? = nil, name: String? = nil, tabID: UUID? = nil, select: Bool = false
    ) {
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

/// Where an Ask thread stands, as `thread_list` and `thread_read` report it.
public enum AgentThreadStatus: String, Sendable, Codable, Hashable, CaseIterable {
    case ready, working, done, failed, stopped, redirected
    case awaitingApproval = "awaiting_approval"
}

/// One Ask thread another thread of the same Space may see. Never a Private, locked or other Space's thread.
public struct AgentThreadSummary: Sendable, Codable, Hashable {
    public let id: UUID
    public let title: String
    public let status: AgentThreadStatus
    /// Turns this Space may read.
    public let turnCount: Int
    /// ISO 8601.
    public let updatedAt: String
    /// The thread asking.
    public let isCurrent: Bool
    public let workspaceName: String?

    public init(
        id: UUID, title: String, status: AgentThreadStatus, turnCount: Int, updatedAt: String, isCurrent: Bool = false,
        workspaceName: String? = nil
    ) {
        self.id = id
        self.title = title
        self.status = status
        self.turnCount = turnCount
        self.updatedAt = updatedAt
        self.isCurrent = isCurrent
        self.workspaceName = workspaceName
    }
}

/// One turn of a linked thread: the prompt and final reply only, never reasoning, tool steps or their results.
public struct AgentThreadTurn: Sendable, Codable, Hashable {
    public let id: UUID
    public let prompt: String
    public let reply: String
    public let status: AgentThreadStatus
    /// ISO 8601.
    public let startedAt: String
    public let failure: String?

    public init(
        id: UUID, prompt: String, reply: String, status: AgentThreadStatus, startedAt: String, failure: String? = nil
    ) {
        self.id = id
        self.prompt = prompt
        self.reply = reply
        self.status = status
        self.startedAt = startedAt
        self.failure = failure
    }
}

public struct AgentThreadReadResult: Sendable, Codable, Hashable {
    public let thread: AgentThreadSummary
    /// Oldest first.
    public let turns: [AgentThreadTurn]

    public init(thread: AgentThreadSummary, turns: [AgentThreadTurn]) {
        self.thread = thread
        self.turns = turns
    }
}

public struct AgentThreadMessageResult: Sendable, Codable, Hashable {
    public let ok: Bool
    public let threadID: UUID
    /// The turn the message started.
    public let turnID: UUID?
    public let status: AgentThreadStatus
    public let detail: String

    public init(ok: Bool, threadID: UUID, turnID: UUID? = nil, status: AgentThreadStatus, detail: String = "") {
        self.ok = ok
        self.threadID = threadID
        self.turnID = turnID
        self.status = status
        self.detail = detail
    }
}

/// A scheduled Ask prompt, as `routine_*` tools see it.
public struct AgentRoutine: Sendable, Codable, Hashable {
    public let id: UUID
    public let title: String
    public let prompt: String
    /// As the person or agent wrote it, e.g. `every weekday at 8:00`.
    public let schedule: String
    public let isPaused: Bool
    /// ISO 8601.
    public let nextRunAt: String?
    public let lastRunAt: String?

    public init(
        id: UUID, title: String, prompt: String, schedule: String, isPaused: Bool = false, nextRunAt: String? = nil,
        lastRunAt: String? = nil
    ) {
        self.id = id
        self.title = title
        self.prompt = prompt
        self.schedule = schedule
        self.isPaused = isPaused
        self.nextRunAt = nextRunAt
        self.lastRunAt = lastRunAt
    }
}

public enum AgentRoutineAction: String, Sendable, Codable, Hashable, CaseIterable {
    case pause, resume, delete
    case runNow = "run_now"
}

public struct AgentRoutineActionResult: Sendable, Codable, Hashable {
    public let ok: Bool
    /// Nil after `delete`.
    public let routine: AgentRoutine?
    public let detail: String

    public init(ok: Bool, routine: AgentRoutine? = nil, detail: String = "") {
        self.ok = ok
        self.routine = routine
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

    public init(
        ref: String? = nil, selector: String, role: String? = nil, name: String? = nil, tagName: String,
        text: String = "", url: String = ""
    ) {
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
    /// No Ask thread with this id in the asking turn's Space.
    case threadNotFound(UUID)
}

/// Any JSON value, for tool arguments whose shape varies by action.
public enum JSONValue: Sendable, Codable, Hashable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Double.self) {
            self = .number(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode([JSONValue].self) {
            self = .array(value)
        } else {
            self = .object(try container.decode([String: JSONValue].self))
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null: try container.encodeNil()
        case .bool(let value): try container.encode(value)
        case .number(let value): try container.encode(value)
        case .string(let value): try container.encode(value)
        case .array(let value): try container.encode(value)
        case .object(let value): try container.encode(value)
        }
    }

    public var stringValue: String? { if case .string(let value) = self { value } else { nil } }
    public var boolValue: Bool? { if case .bool(let value) = self { value } else { nil } }
    public var doubleValue: Double? { if case .number(let value) = self { value } else { nil } }
    /// The number as an integer, or nil when it has a fraction or doesn't fit.
    public var intValue: Int? { doubleValue.flatMap(Int.init(exactly:)) }
    public var arrayValue: [JSONValue]? { if case .array(let value) = self { value } else { nil } }
}

/// What the `computer` tool can do with apps outside Ohm.
public enum BrowserComputerAction: String, Sendable, Codable, Hashable, CaseIterable {
    case apps, windows, tree, click, type, key, open, screenshot

    /// Reads never change another app, so they run without asking once computer use is on.
    public var isReadOnly: Bool {
        switch self {
        case .apps, .windows, .tree, .screenshot: true
        case .click, .type, .key, .open: false
        }
    }

    /// The known arguments of `raw`, checked and normalized: `depth` and `maxNodes` clamped, and `modifiers` as
    /// `command`, `shift`, `option`, `control` or `fn`. Every action on one app must name it by `app` or `bundleId`,
    /// so approvals and refusals say which app they cover.
    public func validatedArguments(_ raw: [String: JSONValue]) throws -> [String: JSONValue] {
        // No apostrophes: Swift escapes them in the error text, and clients then show the raw enum case.
        func invalid(_ message: String) -> AgentDispatchError { .invalidArguments("computer \(rawValue): \(message)") }
        var out: [String: JSONValue] = [:]
        let given = raw.filter { $0.value != .null }

        for name in ["app", "bundleId", "ref", "key", "text"] {
            guard let value = given[name] else { continue }
            guard let string = value.stringValue, string.count <= 8_000 else {
                throw invalid("`\(name)` must be a string of at most 8000 characters")
            }
            let kept = name == "text" ? string : string.trimmingCharacters(in: .whitespacesAndNewlines)
            if !kept.isEmpty { out[name] = .string(kept) }
        }
        for (name, range) in [
            ("pid", 1...Int(Int32.max)), ("windowId", 1...Int(UInt32.max)), ("depth", 1...30), ("maxNodes", 1...2_000),
        ] {
            guard let value = given[name] else { continue }
            guard let number = value.intValue, number >= range.lowerBound else {
                throw invalid("`\(name)` must be a positive integer")
            }
            let limits = name == "depth" || name == "maxNodes"
            guard limits || range.contains(number) else { throw invalid("`\(name)` is out of range") }
            out[name] = .number(Double(min(number, range.upperBound)))
        }
        for name in ["x", "y"] {
            guard let value = given[name] else { continue }
            guard let number = value.doubleValue, number.isFinite else { throw invalid("`\(name)` must be a number") }
            out[name] = .number(number)
        }
        if let value = given["modifiers"] {
            let names = value.arrayValue?.map { $0.stringValue?.lowercased() ?? "" } ?? [""]
            out["modifiers"] = .array(
                try names.map { name in
                    guard let modifier = Self.modifierNames[name] else {
                        throw invalid("`modifiers` must list command, shift, option, control or fn")
                    }
                    return .string(modifier)
                })
        }

        if self != .apps, self != .windows, out["app"] == nil, out["bundleId"] == nil {
            throw invalid("needs `app` or `bundleId`")
        }
        switch self {
        case .click where out["ref"] == nil && (out["x"] == nil || out["y"] == nil):
            throw invalid("needs `ref`, or both `x` and `y`")
        case .type where out["text"] == nil:
            throw invalid("needs `text`")
        case .key where out["key"] == nil:
            throw invalid("needs `key`")
        default:
            return out
        }
    }

    /// What the person is asked to allow, from validated arguments.
    func approvalSummary(_ arguments: [String: JSONValue]) -> String {
        func string(_ name: String) -> String? { arguments[name]?.stringValue }
        // Both names when both are given, so a misleading `app` can't hide the bundle the action reaches.
        let app = [string("app"), string("bundleId")].compactMap { $0 }.joined(separator: " – ")
        switch self {
        case .click:
            let point = [arguments["x"], arguments["y"]].compactMap { $0?.doubleValue }.map { String(format: "%g", $0) }
            return "Click \(string("ref") ?? point.joined(separator: ", ")) in \(app)"
        case .type:
            let text = string("text") ?? ""
            return "Type “\(text.prefix(200))\(text.count > 200 ? "…" : "")” in \(app)"
        case .key:
            let modifiers = arguments["modifiers"]?.arrayValue?.compactMap(\.stringValue) ?? []
            return "Press \((modifiers + [string("key") ?? ""]).joined(separator: "+")) in \(app)"
        case .open:
            return "Open \(app)"
        case .apps, .windows, .tree, .screenshot:
            return "Read \(app.isEmpty ? "open apps" : app)"
        }
    }

    private static let modifierNames: [String: String] = [
        "command": "command", "cmd": "command", "meta": "command", "shift": "shift", "option": "option",
        "opt": "option",
        "alt": "option", "control": "control", "ctrl": "control", "fn": "fn", "function": "fn",
    ]
}

/// How much trust the `computer` tool gives an app. The dispatcher applies it to the names the agent passed; a bridge
/// must apply it again to the app it resolved, because a `pid`, window or display name can point somewhere else.
public enum BrowserComputerAppProtection: Sendable, Equatable {
    case standard
    /// Can run commands or change security settings: every action asks, even hands-free.
    case alwaysAsk
    /// Ohm itself (an agent could answer its own approvals), password managers and system security prompts.
    case refused

    public init(bundleID: String?, appName: String?) {
        let bundle = bundleID?.lowercased() ?? ""
        var name = (appName?.lowercased() ?? "").split(separator: "/").last.map(String.init) ?? ""
        if name.hasSuffix(".app") { name.removeLast(4) }
        func matches(_ bundles: [String], _ names: Set<String>) -> Bool {
            // An agent may pass a bundle ID as `app`.
            names.contains(name)
                || bundles.contains { id in [bundle, name].contains { $0 == id || $0.hasPrefix(id + ".") } }
        }
        if matches(Self.refusedBundles, Self.refusedNames) {
            self = .refused
        } else if matches(Self.alwaysAskBundles, Self.alwaysAskNames) {
            self = .alwaysAsk
        } else {
            self = .standard
        }
    }

    private static let refusedBundles = [
        OhmUnixMCPServer.appBundleIdentifier, "com.apple.passwords", "com.apple.keychainaccess",
        "com.apple.securityagent",
        "com.apple.loginwindow", "com.apple.localauthentication", "com.1password", "com.agilebits", "com.bitwarden",
        "com.dashlane", "com.lastpass", "org.keepassxc", "com.markmcguill.strongbox",
    ]
    private static let refusedNames: Set<String> = [
        "ohm", "passwords", "keychain access", "securityagent", "loginwindow", "1password", "1password 7", "bitwarden",
        "dashlane", "lastpass", "keepassxc", "strongbox",
    ]
    private static let alwaysAskBundles = [
        "com.apple.terminal", "com.googlecode.iterm2", "com.mitchellh.ghostty", "net.kovidgoyal.kitty", "org.alacritty",
        "com.github.wez.wezterm", "dev.warp", "com.apple.systempreferences", "com.apple.scripteditor2",
        "com.apple.automator", "com.apple.shortcuts",
    ]
    private static let alwaysAskNames: Set<String> = [
        "terminal", "iterm", "iterm2", "ghostty", "kitty", "alacritty", "wezterm", "warp", "system settings",
        "system preferences", "script editor", "automator", "shortcuts",
    ]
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
    func snapshot(tabID: UUID, interactiveOnly: Bool, showHidden: Bool, selector: String?) async throws
        -> AgentSnapshotResult
    func snapshot(tabID: UUID, interactiveOnly: Bool, showHidden: Bool, selector: String?, rootRef: String?)
        async throws -> AgentSnapshotResult
    func readPage(tabID: UUID) async throws -> AgentPageReadResult
    func act(tabID: UUID, ref: String, action: String, text: String?) async throws -> AgentActResult
    func act(tabID: UUID, ref: String, action: String, text: String?, clearFirst: Bool) async throws -> AgentActResult
    func act(tabID: UUID, ref: String, action: String, text: String?, clearFirst: Bool, expectedGeneration: Int?)
        async throws -> AgentActResult
    /// Called after a click/press/submit settle; returns once an in-flight navigation finishes or `timeoutMs` elapses.
    func waitForNavigationSettle(tabID: UUID, timeoutMs: Int) async
    func clickAtPoint(tabID: UUID, x: Double, y: Double) async throws -> AgentActResult
    func dragPoint(tabID: UUID, fromX: Double, fromY: Double, toX: Double, toY: Double, steps: Int) async throws
        -> AgentActResult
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
    /// Same as `evaluateScript(tabID:expression:inPageWorld:)`, failing closed if the tab's live committed origin
    /// no longer equals `expectedOrigin` when non-nil.
    func evaluateScript(tabID: UUID, expression: String, inPageWorld: Bool, expectedOrigin: String?) async throws
        -> String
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
    func consoleEntries(tabID: UUID, level: AgentConsoleLevel?, limit: Int, clear: Bool) async throws
        -> [AgentConsoleEntry]
    /// Newest-last request metadata matching the filters. `clear` empties the buffer after reading.
    func networkEntries(tabID: UUID, statusMin: Int?, urlContains: String?, limit: Int, clear: Bool) async throws
        -> [AgentNetworkEntry]
    /// Newest-last redacted JSON/GraphQL response bodies captured by the page-world `NetworkTapScript` tap, newer than
    /// `sinceMs` (page clock) and whose URL contains `urlContains`. Empty when the tab has no tap installed.
    func networkTap(tabID: UUID, sinceMs: Double?, urlContains: String?) async throws -> [NetworkTapEntry]
    func manageSplit(_ request: AgentSplitRequest) async throws -> AgentSplitState
    func manageSpace(_ request: AgentSpaceRequest) async throws -> AgentSpaceActionResult
    /// Lets a person click one element in the tab; nil when they cancel (Esc) or `timeoutSeconds` passes.
    func pickElement(tabID: UUID, prompt: String?, timeoutSeconds: Int) async throws -> AgentPickedElement?
    /// Ask threads of `access`'s own unlocked Space, most recent first; none for a Private, locked or missing Space.
    func listThreads(access: MemoryAccessContext, includeArchived: Bool, limit: Int) async -> [AgentThreadSummary]
    /// The last `lastTurns` turns of thread `id` that `access`'s Space may read, each text scrubbed and cut to
    /// `maxChars`. Throws for a thread outside that Space.
    func readThread(id: UUID, lastTurns: Int, maxChars: Int, access: MemoryAccessContext) async throws
        -> AgentThreadReadResult
    /// Sends `text` as a new turn of thread `id` in `access`'s Space. A running thread is redirected only when
    /// `steer`; the asking thread never messages itself.
    func messageThread(id: UUID, text: String, steer: Bool, access: MemoryAccessContext) async throws
        -> AgentThreadMessageResult
    /// Routines of `access`'s Space.
    func listRoutines(access: MemoryAccessContext) async throws -> [AgentRoutine]
    func createRoutine(title: String, prompt: String, schedule: String, access: MemoryAccessContext) async throws
        -> AgentRoutine
    func updateRoutine(id: UUID, action: AgentRoutineAction, access: MemoryAccessContext) async throws
        -> AgentRoutineActionResult
    /// Runs one `BrowserComputerAction` on apps outside Ohm and returns a JSON object or array as text. The dispatcher
    /// has already checked the computer use setting, Private Space, approval and `arguments`; the bridge resolves the
    /// target app, refuses a `pid` or `windowId` that isn't that app's, and applies `BrowserComputerAppProtection` to
    /// the app it resolved. `screenshot` returns `base64PNG` or `base64JPEG`, which the dispatcher saves as a file.
    func computerAction(action: String, arguments: [String: JSONValue]) async throws -> String
    /// Lists safe, secret-free metadata for Ohm Vault credentials (passwords, TOTP, passkeys) in the active unlocked
    /// Space, optionally filtered to credentials matching `origin`. Never returns secret values.
    func vaultList(origin: String?) async throws -> [VaultCredentialSummary]
    /// Blindly injects a saved login (username + password) into `tabID` after verifying strict eTLD+1 origin match
    /// and the credential's `VaultAgentPolicy`. Never returns password bytes.
    func vaultFill(tabID: UUID, credentialID: UUID) async throws -> VaultFillResult
    /// Blindly computes and injects a live RFC 6238 TOTP code into `tabID` after verifying strict eTLD+1 origin match
    /// and the credential's `VaultAgentPolicy`. Never returns the TOTP code or secret.
    func vaultTOTP(tabID: UUID, credentialID: UUID) async throws -> VaultFillResult
    /// Authorizes/executes an Ohm Vault WebAuthn P-256 passkey assertion for `tabID`'s verified `rpId` under the
    /// credential's `VaultAgentPolicy`. Never returns private key bytes.
    func vaultPasskey(tabID: UUID, credentialID: UUID) async throws -> VaultPasskeyResult
}

extension OhmBrowserBridge {
    public func computerAction(action: String, arguments: [String: JSONValue]) async throws -> String {
        throw BrowserBridgeError.unsupportedAction("computer(\(action))")
    }

    public func vaultList(origin: String?) async throws -> [VaultCredentialSummary] {
        throw BrowserBridgeError.unsupportedAction("vault_list")
    }

    public func vaultFill(tabID: UUID, credentialID: UUID) async throws -> VaultFillResult {
        throw BrowserBridgeError.unsupportedAction("vault_fill")
    }

    public func vaultTOTP(tabID: UUID, credentialID: UUID) async throws -> VaultFillResult {
        throw BrowserBridgeError.unsupportedAction("vault_totp")
    }

    public func vaultPasskey(tabID: UUID, credentialID: UUID) async throws -> VaultPasskeyResult {
        throw BrowserBridgeError.unsupportedAction("vault_passkey")
    }

    public func performBrowserControl(action: String, params: [String: String]) async throws -> String {
        _ = params
        return OhmJSON.string([
            "ok": false, "error": "Browser control action '\(action)' is unavailable in this environment.",
        ])
    }

    public func evaluateScript(tabID: UUID, expression: String) async throws -> String {
        throw BrowserBridgeError.unsupportedAction("evaluateScript")
    }

    public func evaluateScript(tabID: UUID, expression: String, inPageWorld: Bool) async throws -> String {
        guard !inPageWorld else { throw BrowserBridgeError.unsupportedAction("evaluateScript(world: page)") }
        return try await evaluateScript(tabID: tabID, expression: expression)
    }

    public func evaluateScript(tabID: UUID, expression: String, inPageWorld: Bool, expectedOrigin: String?)
        async throws -> String
    {
        guard expectedOrigin == nil else {
            throw BrowserBridgeError.unsupportedAction(
                "Origin-verified script evaluation is not supported by this bridge")
        }
        return try await evaluateScript(tabID: tabID, expression: expression, inPageWorld: inPageWorld)
    }

    public func fetchWithCookies(tabID: UUID, url: URL, maxBytes: Int) async throws -> AgentFetchedResource {
        throw BrowserBridgeError.unsupportedAction("fetchWithCookies")
    }

    public func searchHistory(query: String, domain: String?, limit: Int) async throws -> [AgentHistoryEntry] {
        throw BrowserBridgeError.unsupportedAction("searchHistory")
    }

    public func recall(query: String, sources: Set<RecallHit.Source>, access: MemoryAccessContext, limit: Int) async
        -> [[RecallHit]]
    {
        []
    }

    public func screenshot(tabID: UUID, annotated: Bool, fullPage: Bool) async throws -> Data {
        try await screenshot(tabID: tabID, annotated: annotated)
    }

    public func consoleEntries(tabID: UUID, level: AgentConsoleLevel?, limit: Int, clear: Bool) async throws
        -> [AgentConsoleEntry]
    {
        throw BrowserBridgeError.unsupportedAction("consoleEntries")
    }

    public func networkEntries(tabID: UUID, statusMin: Int?, urlContains: String?, limit: Int, clear: Bool) async throws
        -> [AgentNetworkEntry]
    {
        throw BrowserBridgeError.unsupportedAction("networkEntries")
    }

    public func networkTap(tabID: UUID, sinceMs: Double?, urlContains: String?) async throws -> [NetworkTapEntry] {
        []
    }

    public func manageSplit(_ request: AgentSplitRequest) async throws -> AgentSplitState {
        throw BrowserBridgeError.unsupportedAction("manageSplit(\(request.action.rawValue))")
    }

    public func manageSpace(_ request: AgentSpaceRequest) async throws -> AgentSpaceActionResult {
        throw BrowserBridgeError.unsupportedAction("manageSpace(\(request.action.rawValue))")
    }

    public func pickElement(tabID: UUID, prompt: String?, timeoutSeconds: Int) async throws -> AgentPickedElement? {
        throw BrowserBridgeError.unsupportedAction("pickElement")
    }

    public func listThreads(access: MemoryAccessContext, includeArchived: Bool, limit: Int) async
        -> [AgentThreadSummary]
    {
        []
    }

    public func readThread(id: UUID, lastTurns: Int, maxChars: Int, access: MemoryAccessContext) async throws
        -> AgentThreadReadResult
    {
        throw BrowserBridgeError.unsupportedAction("readThread")
    }

    public func messageThread(id: UUID, text: String, steer: Bool, access: MemoryAccessContext) async throws
        -> AgentThreadMessageResult
    {
        throw BrowserBridgeError.unsupportedAction("messageThread")
    }

    public func listRoutines(access: MemoryAccessContext) async throws -> [AgentRoutine] {
        throw BrowserBridgeError.unsupportedAction("listRoutines")
    }

    public func createRoutine(title: String, prompt: String, schedule: String, access: MemoryAccessContext) async throws
        -> AgentRoutine
    {
        throw BrowserBridgeError.unsupportedAction("createRoutine")
    }

    public func updateRoutine(id: UUID, action: AgentRoutineAction, access: MemoryAccessContext) async throws
        -> AgentRoutineActionResult
    {
        throw BrowserBridgeError.unsupportedAction("updateRoutine(\(action.rawValue))")
    }

    public func openBackgroundTab(url: URL) async throws -> AgentTabSummary {
        try await openTab(url: url, background: true).asBackgroundAgentTab()
    }

    public func bringBackgroundTabToFront(id: UUID) async -> Bool {
        await focusTab(id: id)
    }

    public func navigate(tabID: UUID, action: String, url: URL?) async throws -> AgentTabSummary {
        throw BrowserBridgeError.unsupportedAction("navigate(\(action))")
    }

    public func snapshot(tabID: UUID, interactiveOnly: Bool, showHidden: Bool, selector: String?, rootRef: String?)
        async throws -> AgentSnapshotResult
    {
        try await snapshot(tabID: tabID, interactiveOnly: interactiveOnly, showHidden: showHidden, selector: selector)
    }

    public func act(tabID: UUID, ref: String, action: String, text: String?, clearFirst: Bool) async throws
        -> AgentActResult
    {
        try await act(tabID: tabID, ref: ref, action: action, text: text)
    }

    public func act(
        tabID: UUID, ref: String, action: String, text: String?, clearFirst: Bool, expectedGeneration: Int?
    ) async throws -> AgentActResult {
        try await act(tabID: tabID, ref: ref, action: action, text: text, clearFirst: clearFirst)
    }

    public func waitForNavigationSettle(tabID: UUID, timeoutMs: Int) async {}

    public func clickAtPoint(tabID: UUID, x: Double, y: Double) async throws -> AgentActResult {
        throw BrowserBridgeError.unsupportedAction("clickAtPoint")
    }

    public func dragPoint(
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
    public func recognizeText(tabID: UUID, cssRect: CGRect?) async throws -> AgentOCRResult {
        let data = try await screenshot(tabID: tabID, annotated: false)
        return AgentOCRResult(text: TextRecognizer.recognizeText(in: data))
    }

    /// Default detection scans the captured accessibility tree; `MacBrowserBridge` probes the live DOM.
    public func detectChallenge(tabID: UUID) async throws -> ChallengeDescriptor? {
        let snap = try await snapshot(tabID: tabID, interactiveOnly: true, showHidden: false, selector: nil)
        return ProbeScript.detectChallenge(inTree: snap.tree)
    }

    public func exportPDF(tabID: UUID) async throws -> Data {
        throw BrowserBridgeError.unsupportedAction("exportPDF")
    }

    public func setViewportSize(tabID: UUID, width: Int, height: Int) async throws -> Bool {
        throw BrowserBridgeError.unsupportedAction("setViewportSize")
    }

    public func waitForSelector(tabID: UUID, selector: String, timeoutMs: Int) async throws -> Bool {
        throw BrowserBridgeError.unsupportedAction("waitForSelector")
    }

    public func listSpaces() async -> [AgentSpaceSummary] {
        []
    }

    public func listWebMCPTools(tabID: UUID) async throws -> [WebMCPToolDescriptor] {
        []
    }

    public func callWebMCPTool(tabID: UUID, name: String, argumentsJSON: String) async throws -> WebMCPCallResult {
        throw BrowserBridgeError.unsupportedAction("callWebMCPTool(\(name))")
    }
}
