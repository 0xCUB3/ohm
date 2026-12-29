import Foundation
import OhmCore
import OhmMemory
import OhmPageProbe

// MARK: - Types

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
    /// A hidden copy an agent explores: in no window, tab list or history, silent, and gone when its work ends.
    public let isHiddenCopy: Bool
    /// Whether the tab is among the person's own, not one an agent keeps apart from them.
    public let isPersons: Bool
    /// Core-prepared Super Copy URL for sharing outside Ohm; nil for Private Spaces.
    public let copiedURLString: String?
    /// Short note when the page failed to load or is still waiting for the server.
    public let loadNote: String?

    public init(
        id: UUID, title: String, urlString: String, isPrivate: Bool = false, isActive: Bool = false,
        isBackground: Bool = false, engine: BrowserEngine = .webkit, spaceID: UUID? = nil, spaceName: String? = nil,
        splitSide: String? = nil, isPinned: Bool = false, isMuted: Bool = false, isPlayingAudio: Bool = false,
        customTitle: String? = nil, isAgentTab: Bool = false, isHiddenCopy: Bool = false, isPersons: Bool = true,
        copiedURLString: String? = nil, loadNote: String? = nil
    ) {
        (self.id, self.title, self.urlString) = (id, title, urlString)
        (self.isPrivate, self.isActive, self.isBackground, self.engine) = (isPrivate, isActive, isBackground, engine)
        (self.spaceID, self.spaceName, self.splitSide) = (spaceID, spaceName, splitSide)
        (self.isPinned, self.isMuted, self.isPlayingAudio) = (isPinned, isMuted, isPlayingAudio)
        (self.customTitle, self.isAgentTab, self.isHiddenCopy) = (customTitle, isAgentTab, isHiddenCopy)
        (self.isPersons, self.copiedURLString, self.loadNote) = (isPersons, copiedURLString, loadNote)
    }

    private enum CodingKeys: String, CodingKey {
        case id, title, urlString, isPrivate, isActive, isBackground, engine
        case spaceID, spaceName, splitSide, isPinned, isMuted, isPlayingAudio, customTitle, isAgentTab
        case isHiddenCopy, isPersons, copiedURLString, loadNote
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        title = try c.decode(String.self, forKey: .title)
        urlString = try c.decode(String.self, forKey: .urlString)
        isPrivate = try c.decodeIfPresent(Bool.self, forKey: .isPrivate) ?? false
        isActive = try c.decodeIfPresent(Bool.self, forKey: .isActive) ?? false
        isBackground = try c.decodeIfPresent(Bool.self, forKey: .isBackground) ?? false
        engine = try c.decodeIfPresent(BrowserEngine.self, forKey: .engine) ?? .webkit
        spaceID = try c.decodeIfPresent(UUID.self, forKey: .spaceID)
        spaceName = try c.decodeIfPresent(String.self, forKey: .spaceName)
        splitSide = try c.decodeIfPresent(String.self, forKey: .splitSide)
        isPinned = try c.decodeIfPresent(Bool.self, forKey: .isPinned) ?? false
        isMuted = try c.decodeIfPresent(Bool.self, forKey: .isMuted) ?? false
        isPlayingAudio = try c.decodeIfPresent(Bool.self, forKey: .isPlayingAudio) ?? false
        customTitle = try c.decodeIfPresent(String.self, forKey: .customTitle)
        isAgentTab = try c.decodeIfPresent(Bool.self, forKey: .isAgentTab) ?? false
        isHiddenCopy = try c.decodeIfPresent(Bool.self, forKey: .isHiddenCopy) ?? false
        isPersons = try c.decodeIfPresent(Bool.self, forKey: .isPersons) ?? true
        copiedURLString = try c.decodeIfPresent(String.self, forKey: .copiedURLString)
        loadNote = try c.decodeIfPresent(String.self, forKey: .loadNote)
    }

    /// Default flags and engine are omitted so tab lists stay compact for models.
    /// Keep `isPrivate`, `isActive`, and `copiedURLString` present for `OhmDaemon`'s `DaemonLiveTabSummary`.
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(title, forKey: .title)
        try c.encode(urlString, forKey: .urlString)
        try c.encode(isPrivate, forKey: .isPrivate)
        try c.encode(isActive, forKey: .isActive)
        if engine != .webkit { try c.encode(engine, forKey: .engine) }
        try c.encodeIfPresent(spaceID, forKey: .spaceID)
        for (name, key) in [
            (spaceName, CodingKeys.spaceName), (splitSide, .splitSide), (customTitle, .customTitle),
            (copiedURLString, .copiedURLString), (loadNote, .loadNote),
        ] {
            try c.encodeIfPresent(name, forKey: key)
        }
        for (flag, key) in [
            (isBackground, CodingKeys.isBackground), (isPinned, .isPinned), (isMuted, .isMuted),
            (isPlayingAudio, .isPlayingAudio), (isAgentTab, .isAgentTab), (isHiddenCopy, .isHiddenCopy),
        ] where flag {
            try c.encode(true, forKey: key)
        }
        if !isPersons { try c.encode(false, forKey: .isPersons) }
    }

    func asBackgroundAgentTab() -> AgentTabSummary {
        AgentTabSummary(
            id: id, title: title, urlString: urlString, isPrivate: isPrivate, isActive: false, isBackground: true,
            engine: engine, spaceID: spaceID, spaceName: spaceName, splitSide: splitSide, isPinned: isPinned,
            isMuted: isMuted, isPlayingAudio: isPlayingAudio, customTitle: customTitle, isAgentTab: true,
            isHiddenCopy: isHiddenCopy, isPersons: false, copiedURLString: copiedURLString)
    }

    /// The tab as another device may see it, at its Super Copy address alone. Nil when it has none, as a file has not,
    /// and for a tab that isn't the person's, whichever agent keeps it.
    func preparedForSharing() -> AgentTabSummary? {
        guard !isPrivate, isPersons, let copiedURLString else { return nil }
        return AgentTabSummary(
            id: id, title: title, urlString: copiedURLString, isActive: isActive, isBackground: isBackground,
            engine: engine, spaceID: spaceID, spaceName: spaceName, splitSide: splitSide, isPinned: isPinned,
            isMuted: isMuted, isPlayingAudio: isPlayingAudio, customTitle: customTitle, isAgentTab: isAgentTab,
            isHiddenCopy: isHiddenCopy, copiedURLString: copiedURLString)
    }
}

/// How a dispatcher answers another device: page addresses leave only as the core prepares them, nothing is saved
/// here for it, and a call on several pages stops once its answer is large enough.
public struct AgentRemoteServing: Sendable {
    // MARK: - Static Variables

    static let maxReadOffset = 1_000_000
    static let maxReadChars = 250_000

    // MARK: - Variables

    public let maxBatchOutputBytes: Int
    /// The Super Copy address of a page, or nil for one that isn't on the web.
    private let linkToShare: @Sendable (String) async -> String?

    // MARK: - Initializers

    public init(
        maxBatchOutputBytes: Int = 1_000_000, linkToShare: @escaping @Sendable (String) async -> String?
    ) {
        (self.maxBatchOutputBytes, self.linkToShare) = (maxBatchOutputBytes, linkToShare)
    }

    // MARK: - Actions

    /// `options` within what one answer reads. An offset past the end is refused, as moving it back would read the same
    /// text again.
    func bounded(_ options: AgentPageReadOptions) throws -> AgentPageReadOptions {
        guard (0...Self.maxReadOffset).contains(options.offset) else {
            throw AgentDispatchError.invalidArguments(
                "`offset` goes up to \(Self.maxReadOffset) from another device.")
        }
        var bounded = options
        bounded.maxChars = options.maxChars.map { min(max($0, 1), Self.maxReadChars) }
        return bounded
    }

    func address(_ raw: String) async -> String { raw.isEmpty ? "" : await linkToShare(raw) ?? "" }

    /// `answer` with the address of every page it is about prepared. What a page itself says stays as it is.
    func prepared(_ answer: String) async -> String {
        guard let value = try? JSONSerialization.jsonObject(with: Data(answer.utf8)) else { return answer }
        return OhmJSON.string(await prepared(value), fallback: answer)
    }

    private func prepared(_ value: Any) async -> Any {
        if let items = value as? [Any] {
            var out: [Any] = []
            for item in items { out.append(await prepared(item)) }
            return out
        }
        // An address that failed is the one the device sent.
        guard var page = value as? [String: Any], page["error"] == nil else { return value }
        for key in ["url", "urlString"] {
            guard let raw = page[key] as? String else { continue }
            let shared = await address(raw)
            page[key] = shared
            if let cite = page["cite"] as? String, let base = raw.split(separator: "#").first {
                page["cite"] = cite.replacingOccurrences(
                    of: base, with: shared.split(separator: "#").first.map(String.init) ?? "")
            }
        }
        for key in ["pages", "openedTabs"] {
            if let nested = page[key] as? [Any] { page[key] = await prepared(nested) }
        }
        return page
    }
}

public struct AgentHistoryEntry: Sendable, Codable, Equatable, Hashable {
    public let title: String
    public let url: String
    public let appName: String
    public let firstVisitedAt: Date
    public let lastVisitedAt: Date
    public let visitCount: Int

    public init(
        title: String, url: String, appName: String, firstVisitedAt: Date, lastVisitedAt: Date, visitCount: Int
    ) {
        self.title = title
        self.url = url
        self.appName = appName
        self.firstVisitedAt = firstVisitedAt
        self.lastVisitedAt = lastVisitedAt
        self.visitCount = visitCount
    }
}

public struct AgentSpaceSummary: Sendable, Codable, Identifiable, Hashable {
    public let id: UUID
    public let name: String
    public let isActive: Bool
    public let tabCount: Int

    public init(id: UUID, name: String, isActive: Bool = false, tabCount: Int = 0) {
        (self.id, self.name, self.isActive, self.tabCount) = (id, name, isActive, tabCount)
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
    /// Short note when the page failed to load or is still waiting for the server.
    public let loadNote: String?

    public init(
        tree: String, diff: String, generation: Int, url: String, title: String,
        refsCount: Int, refs: [PageRef] = [], loadNote: String? = nil
    ) {
        (self.tree, self.diff, self.generation, self.url) = (tree, diff, generation, url)
        (self.title, self.refsCount, self.refs, self.loadNote) = (title, refsCount, refs, loadNote)
    }

    public init(snapshot: PageSnapshot, loadNote: String? = nil) {
        self.init(
            tree: snapshot.tree, diff: snapshot.diff, generation: snapshot.generation, url: snapshot.url,
            title: snapshot.title, refsCount: snapshot.refs.count, refs: snapshot.refs, loadNote: loadNote)
    }

    public var pageSnapshot: PageSnapshot {
        PageSnapshot(
            generation: generation, url: url, title: title,
            origin: ProbeScript.originString(for: URL(string: url)) ?? "",
            tree: tree, diff: diff, refs: refs, truncated: false)
    }

    public var annotatedOverlays: [AnnotatedOverlayDescriptor] { pageSnapshot.annotatedOverlays }

    private enum CodingKeys: String, CodingKey {
        case tree, diff, generation, url, title, refsCount, refs, loadNote
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        tree = try c.decode(String.self, forKey: .tree)
        diff = try c.decode(String.self, forKey: .diff)
        generation = try c.decode(Int.self, forKey: .generation)
        url = try c.decode(String.self, forKey: .url)
        title = try c.decode(String.self, forKey: .title)
        refsCount = try c.decode(Int.self, forKey: .refsCount)
        refs = try c.decodeIfPresent([PageRef].self, forKey: .refs) ?? []
        loadNote = try c.decodeIfPresent(String.self, forKey: .loadNote)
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
        (self.text, self.url) = (text, url)
    }
}

public struct AgentPageReadResult: Sendable, Codable, Hashable {
    public let title: String
    public let url: String
    public let paragraphs: [String]
    public let links: [AgentPageLink]
    public let nextOffset: Int?
    public let startsAtFragment: Bool?
    public let media: [PageMediaItem]?
    public let metadata: [String: String]?
    /// Short note when the page failed to load or is still waiting for the server.
    public let loadNote: String?

    public init(
        title: String, url: String, paragraphs: [String], links: [AgentPageLink], nextOffset: Int? = nil,
        startsAtFragment: Bool = false, media: [PageMediaItem] = [], metadata: [String: String] = [:],
        loadNote: String? = nil
    ) {
        (self.title, self.url, self.paragraphs, self.links, self.nextOffset) = (
            title, url, paragraphs, links, nextOffset
        )
        self.startsAtFragment = startsAtFragment ? true : nil
        self.media = media.isEmpty ? nil : media
        self.metadata = metadata.isEmpty ? nil : metadata
        self.loadNote = loadNote
    }
}

public struct AgentPageReadOptions: Sendable, Hashable {
    public var offset = 0
    public var maxChars: Int?
    public var includesHidden = false
    public var fromTop = false

    public init() {}

    /// Where a read of `budget` characters ends, or nil when that is past any text.
    public func end(ofReading budget: Int) -> Int? {
        let (end, overflows) = offset.addingReportingOverflow(budget)
        return overflows ? nil : end
    }
}

public enum AgentShowTarget: Sendable, Hashable {
    case place(PagePlace)
    case ref(String)
    case top, bottom
}

public struct AgentActResult: Sendable, Codable, Hashable {
    public let ok: Bool
    public let ref: String
    public let action: String
    public let detail: String

    public init(ok: Bool, ref: String, action: String, detail: String = "") {
        (self.ok, self.ref, self.action, self.detail) = (ok, ref, action, detail)
    }
}

public struct AgentActPlace: Sendable, Equatable {
    public var at: CGPoint?
    public var to: CGPoint?
    public var toRef: String?
    var found: PageRef?

    public init(at: CGPoint? = nil, to: CGPoint? = nil, toRef: String? = nil) {
        (self.at, self.to, self.toRef) = (at, to, toRef)
    }
}

/// Names an element of a page by CSS selector, or by role and accessible name.
public struct AgentElementQuery: Sendable, Hashable {
    public let selector: String?
    public let role: String?
    public let name: String?
    /// Whether a name that only contains `name` is no match.
    public let isExactName: Bool

    public init?(selector: String? = nil, role: String? = nil, name: String? = nil, isExactName: Bool = false) {
        guard selector != nil || role != nil || name != nil else { return nil }
        (self.selector, self.role, self.name, self.isExactName) = (selector, role, name, isExactName)
    }

    /// The same element, once the ref that named it went stale: nothing that merely resembles it will do.
    var exactly: AgentElementQuery? {
        AgentElementQuery(selector: selector, role: role, name: name, isExactName: true)
    }
}

public struct AgentMenuCommand: Sendable, Codable, Hashable {
    public let name: String
    public let title: String
    public let isOn: Bool?
    public let isDestructive: Bool

    public init(name: String, title: String, isOn: Bool? = nil, isDestructive: Bool = false) {
        (self.name, self.title, self.isOn, self.isDestructive) = (name, title, isOn, isDestructive)
    }
}

public enum AgentConsoleLevel: String, Sendable, Codable, Hashable, CaseIterable {
    case debug, log, info, warn, error
}

public struct AgentConsoleEntry: Sendable, Codable, Hashable {
    public let level: AgentConsoleLevel
    public let message: String
    public let source: String?
    public let timestampMs: Double

    public init(
        level: AgentConsoleLevel, message: String, source: String? = nil,
        timestampMs: Double = Date().timeIntervalSince1970 * 1000
    ) {
        (self.level, self.message, self.source, self.timestampMs) = (level, message, source, timestampMs)
    }
}

/// Metadata of one recent network request from a tab (never bodies or headers).
public struct AgentNetworkEntry: Sendable, Codable, Hashable {
    public let method: String
    public let url: String
    public let status: Int?
    public let resourceType: String?
    public let mimeType: String?
    public let durationMs: Double?
    public let transferSize: Int?
    public let errorText: String?
    public let timestampMs: Double

    public init(
        method: String, url: String, status: Int? = nil, resourceType: String? = nil, mimeType: String? = nil,
        durationMs: Double? = nil, transferSize: Int? = nil, errorText: String? = nil,
        timestampMs: Double = Date().timeIntervalSince1970 * 1000
    ) {
        (self.method, self.url, self.status, self.resourceType) = (method, url, status, resourceType)
        (self.mimeType, self.durationMs, self.transferSize) = (mimeType, durationMs, transferSize)
        (self.errorText, self.timestampMs) = (errorText, timestampMs)
    }
}

// MARK: - Errors & JSON

public enum BrowserBridgeError: Error, Sendable, Equatable {
    case tabNotFound(UUID)
    case noActiveTab
    case unsupportedAction(String)
    case navigationFailed(String)
    case scriptError(String)
}

extension BrowserBridgeError: LocalizedError, CustomStringConvertible {
    public var description: String {
        switch self {
        case .tabNotFound(let id): "There is no tab \(id.uuidString)."
        case .noActiveTab: "No tab is open."
        case .unsupportedAction(let detail) where !detail.contains(" "): "Ohm can't do \(detail) here."
        case .unsupportedAction(let detail), .navigationFailed(let detail), .scriptError(let detail): detail
        }
    }

    public var errorDescription: String? { description }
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
        let c = try decoder.singleValueContainer()
        if c.decodeNil() {
            self = .null
        } else if let v = try? c.decode(Bool.self) {
            self = .bool(v)
        } else if let v = try? c.decode(Double.self) {
            self = .number(v)
        } else if let v = try? c.decode(String.self) {
            self = .string(v)
        } else if let v = try? c.decode([JSONValue].self) {
            self = .array(v)
        } else {
            self = .object(try c.decode([String: JSONValue].self))
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .bool(let v): try c.encode(v)
        case .number(let v): try c.encode(v)
        case .string(let v): try c.encode(v)
        case .array(let v): try c.encode(v)
        case .object(let v): try c.encode(v)
        }
    }

    public var stringValue: String? { if case .string(let v) = self { v } else { nil } }
    public var boolValue: Bool? { if case .bool(let v) = self { v } else { nil } }
    public var doubleValue: Double? { if case .number(let v) = self { v } else { nil } }
    public var intValue: Int? { doubleValue.flatMap(Int.init(exactly:)) }
    public var arrayValue: [JSONValue]? { if case .array(let v) = self { v } else { nil } }
}

// MARK: - Computer Use

public enum BrowserComputerAction: String, Sendable, Codable, Hashable, CaseIterable {
    case state, act, steps, windows

    private static let modifierNames: [String: String] = [
        "command": "command", "cmd": "command", "meta": "command", "shift": "shift", "option": "option",
        "opt": "option", "alt": "option", "control": "control", "ctrl": "control", "fn": "fn", "function": "fn",
    ]

    public var isReadOnly: Bool { self == .state || self == .windows }

    var entersText: Bool { false }

    public func isMutating(_ arguments: [String: JSONValue]) -> Bool {
        switch self {
        case .state, .windows: return false
        case .act: return arguments["do"]?.stringValue?.lowercased() != "show"
        case .steps:
            return Self.steps(in: arguments).contains { $0.action.isMutating($0.arguments) }
        }
    }

    public func validatedArguments(_ raw: [String: JSONValue]) throws -> [String: JSONValue] {
        func invalid(_ message: String) -> AgentDispatchError { .invalidArguments("computer \(rawValue): \(message)") }
        var out: [String: JSONValue] = [:]
        let given = raw.filter { $0.value != .null }

        for name in ["app", "bundleId", "state", "ref", "toRef", "key", "text", "query", "do"] where given[name] != nil
        {
            guard let string = given[name]?.stringValue else { throw invalid("`\(name)` must be a string") }
            let kept = name == "text" ? string : string.trimmingCharacters(in: .whitespacesAndNewlines)
            if !kept.isEmpty || (name == "text" && given["replace"]?.boolValue == true) || name == "text" {
                out[name] = name == "do" ? .string(kept.lowercased()) : .string(kept)
            }
        }
        for (name, known) in [
            ("button", ["left", "right"]), ("direction", ["up", "down", "left", "right", "top", "bottom"]),
        ] where given[name] != nil {
            guard let string = given[name]?.stringValue?.lowercased(), known.contains(string) else {
                throw invalid("`\(name)` must be one of \(known.joined(separator: ", "))")
            }
            out[name] = .string(string)
        }
        for (name, range) in [
            ("pid", 1...Int(Int32.max)), ("windowId", 1...Int(UInt32.max)), ("count", 1...3), ("pages", 1...20),
        ] where given[name] != nil {
            guard let number = given[name]?.intValue, range.contains(number) else {
                throw invalid("`\(name)` must be a whole number from \(range.lowerBound)")
            }
            out[name] = .number(Double(number))
        }
        for name in ["x", "y", "toX", "toY", "seconds"] where given[name] != nil {
            guard let number = given[name]?.doubleValue, number.isFinite else {
                throw invalid("`\(name)` must be a number")
            }
            out[name] = .number(number)
        }
        if let value = given["region"] {
            let sides = value.arrayValue?.compactMap(\.doubleValue).filter(\.isFinite) ?? []
            guard sides.count == 4, sides[2] > 0, sides[3] > 0 else {
                throw invalid("`region` must be x, y, width and height")
            }
            out["region"] = .array(sides.map(JSONValue.number))
        }
        if let value = given["path"] {
            let names =
                value.arrayValue?.compactMap(\.stringValue) ?? value.stringValue?.split(separator: ">").map(String.init)
            guard let names else { throw invalid("`path` must list menu names, such as File, Save") }
            out["path"] = .array(names.map { .string($0.trimmingCharacters(in: .whitespaces)) })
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
        for name in ["front", "full", "picture", "replace", "gone", "open"] where given[name] != nil {
            guard given[name]?.boolValue != nil else { throw invalid("`\(name)` must be true or false") }
            out[name] = given[name]
        }

        if self != .windows, out["app"] == nil, out["bundleId"] == nil {
            throw invalid("needs `app` or `bundleId`")
        }
        if self == .act {
            guard let kindRaw = out["do"]?.stringValue, let kind = BrowserComputerActKind(rawValue: kindRaw) else {
                let known = BrowserComputerActKind.allCases.map(\.rawValue).joined(separator: ", ")
                throw invalid("needs `do` of \(known)")
            }
            switch kind {
            case .click where !Self.hasPlace(out), .drag where !Self.hasPlace(out):
                throw invalid("needs `ref`, or both `x` and `y`")
            case .drag where !Self.hasPlace(out, "toRef", "toX", "toY"):
                throw invalid("needs `toRef`, or both `toX` and `toY`")
            case .type where out["text"] == nil, .set where out["text"] == nil:
                throw invalid("needs `text`")
            case .set where out["ref"] == nil:
                throw invalid("needs `ref`")
            case .scroll where out["ref"] == nil && out["direction"] == nil:
                throw invalid("needs `ref` or `direction`")
            case .key where out["key"] == nil:
                throw invalid("needs `key`")
            default: break
            }
        }
        if self == .steps {
            out["steps"] = .array(try Self.validatedSteps(given["steps"], of: out))
        }
        return out
    }

    static func validatedSteps(_ value: JSONValue?, of call: [String: JSONValue]) throws -> [JSONValue] {
        let rawSteps = value?.arrayValue ?? []
        guard !rawSteps.isEmpty else { throw AgentDispatchError.invalidArguments("computer steps: needs `steps`") }
        let targetKeys: Set<String> = ["app", "bundleId", "pid", "windowId"]
        let target = call.filter { targetKeys.contains($0.key) }
        return try rawSteps.map { step in
            guard case .object(let given) = step else {
                throw AgentDispatchError.invalidArguments("computer steps: each step must be an object")
            }
            let rawAction = given["action"]?.stringValue?.lowercased()
            let action: BrowserComputerAction
            var merged = given.filter { !targetKeys.contains($0.key) }.merging(target) { $1 }
            if let rawAction, let direct = BrowserComputerAction(rawValue: rawAction), direct != .steps {
                action = direct
            } else if let rawAction, BrowserComputerActKind(rawValue: rawAction) != nil {
                action = .act
                merged["do"] = .string(rawAction)
            } else {
                throw AgentDispatchError.invalidArguments(
                    "computer steps: each step needs `action` of state, act, or a gesture like click/type/key")
            }
            var checked = try action.validatedArguments(merged)
            checked["action"] = .string(action.rawValue)
            return .object(checked)
        }
    }

    static func steps(in call: [String: JSONValue]) -> [(action: BrowserComputerAction, arguments: [String: JSONValue])]
    {
        (call["steps"]?.arrayValue ?? []).compactMap { step in
            guard case .object(var args) = step,
                let raw = args["action"]?.stringValue?.lowercased(),
                let action = BrowserComputerAction(rawValue: raw)
            else { return nil }
            args["action"] = nil
            return (action, args)
        }
    }

    static func texts(typedBy call: [String: JSONValue]) -> [String] {
        let typed = steps(in: call).filter {
            $0.action == .act
                && ($0.arguments["do"]?.stringValue.flatMap(BrowserComputerActKind.init)?.entersText == true)
        }.map(\.arguments)
        let texts = ([call] + typed).compactMap { $0["text"]?.stringValue }
        return texts.count > 1 ? texts + [texts.joined()] : texts
    }

    static func stepSummary(_ call: [String: JSONValue]) -> String {
        steps(in: call).enumerated().map { "\($0 + 1). \($1.action.approvalSummary($1.arguments))" }
            .joined(separator: "\n")
    }

    private static func hasPlace(
        _ arguments: [String: JSONValue], _ ref: String = "ref", _ x: String = "x", _ y: String = "y"
    ) -> Bool {
        arguments[ref] != nil || (arguments[x] != nil && arguments[y] != nil)
    }

    func approvalSummary(_ arguments: [String: JSONValue], pressing name: String? = nil) -> String {
        func string(_ key: String) -> String? { arguments[key]?.stringValue }
        let app = [string("app"), string("bundleId")].compactMap { $0 }.joined(separator: " – ")
        switch self {
        case .state, .windows: return "Read \(app.isEmpty ? "open apps" : app)"
        case .steps: return "Take \(arguments["steps"]?.arrayValue?.count ?? 0) steps in \(app)"
        case .act:
            let kind = string("do") ?? "act"
            let place =
                name.map { "“\($0.prefix(80))”" } ?? string("ref")
                ?? [arguments["x"], arguments["y"]].compactMap { $0?.doubleValue }.map { String(format: "%g", $0) }
                .joined(separator: ", ")
            let text = string("text").map { "“\($0.prefix(200))\($0.count > 200 ? "…" : "")”" } ?? ""
            let suffix = arguments["front"]?.boolValue == true ? " (foreground)" : ""
            return switch kind {
            case "click": "Click \(place) in \(app)\(suffix)"
            case "drag": "Drag \(place) in \(app)\(suffix)"
            case "type": "Type \(text) in \(app)\(suffix)"
            case "set": "Set \(place) to \(text) in \(app)\(suffix)"
            case "select": "Select \(text.isEmpty ? place : text) in \(app)\(suffix)"
            case "scroll": "Scroll in \(app)\(suffix)"
            case "menu":
                "Choose \((arguments["path"]?.arrayValue?.compactMap(\.stringValue) ?? []).joined(separator: " > ")) in \(app)"
            case "key":
                "Press \((arguments["modifiers"]?.arrayValue?.compactMap(\.stringValue) ?? [] + [string("key") ?? ""]).joined(separator: "+")) in \(app)"
            case "show": "Hand off \(app) to person"
            default: "\(kind) in \(app)\(suffix)"
            }
        }
    }
}

/// Trust level for apps targeted by `computer`. Re-applied by bridges to resolved apps because a `pid`, window or
/// display name can resolve elsewhere.
public enum BrowserComputerAppProtection: Sendable, Equatable {
    case standard
    case alwaysAsk
    case refused

    private static let refusedBundles = [
        OhmUnixMCPServer.appBundleIdentifier, "com.apple.passwords", "com.apple.keychainaccess",
        "com.apple.securityagent", "com.apple.loginwindow", "com.apple.localauthentication", "com.1password",
        "com.agilebits", "com.bitwarden", "com.dashlane", "com.lastpass", "org.keepassxc", "com.markmcguill.strongbox",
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

    public init(bundleID: String?, appName: String?) {
        let bundle = bundleID?.lowercased() ?? ""
        var name = (appName?.lowercased() ?? "").split(separator: "/").last.map(String.init) ?? ""
        if name.hasSuffix(".app") { name.removeLast(4) }
        func matches(_ bundles: [String], _ names: Set<String>) -> Bool {
            names.contains(name)
                || bundles.contains { id in [bundle, name].contains { $0 == id || $0.hasPrefix(id + ".") } }
        }
        self =
            matches(Self.refusedBundles, Self.refusedNames)
            ? .refused : matches(Self.alwaysAskBundles, Self.alwaysAskNames) ? .alwaysAsk : .standard
    }
}

/// What an agent was last shown of a tab, whose refs it still goes by.
public struct AgentTabOutline: Sendable, Hashable {
    public let snapshot: AgentSnapshotResult
    /// Whether it left out what can't be acted on, which decides how its refs are numbered.
    public let interactiveOnly: Bool

    public init(snapshot: AgentSnapshotResult, interactiveOnly: Bool) {
        (self.snapshot, self.interactiveOnly) = (snapshot, interactiveOnly)
    }
}

/// Compact timestamped storyboard contact sheet returned by `videoStoryboard`.
public struct BrowserMediaStoryboard: Sendable {
    public let picture: BrowserPagePicture
    public let frameCount: Int
    public let timestamps: [Double]

    public init(picture: BrowserPagePicture, frameCount: Int, timestamps: [Double]) {
        self.picture = picture
        self.frameCount = frameCount
        self.timestamps = timestamps
    }
}

/// Bounded on-device audio transcription returned when page captions are absent.
public struct BrowserMediaAudioTranscript: Sendable {
    public let status: String
    public let source: String
    public let language: String?
    public let cues: [PageTranscript.Cue]
    public let isTruncated: Bool

    public init(
        status: String, source: String, language: String?, cues: [PageTranscript.Cue], isTruncated: Bool
    ) {
        self.status = status
        self.source = source
        self.language = language
        self.cues = cues
        self.isTruncated = isTruncated
    }
}

/// A paired Mac reachable over Device Link.
public struct AgentPeerMac: Sendable, Equatable, Identifiable {
    public let id: UUID
    public let name: String

    public init(id: UUID, name: String) { (self.id, self.name) = (id, name) }
}

// MARK: - Bridge Protocol

/// Bridge protocol implemented by `Apps/OhmMac` (and test doubles) to expose live browser tabs to agents.
public protocol OhmBrowserBridge: Sendable {
    func listTabs(includePrivate: Bool) async -> [AgentTabSummary]
    func takenOutTabs() async -> Set<UUID>
    /// Paired Macs this chat may call browser tools on.
    func peerMacs() async -> [AgentPeerMac]
    /// Runs `tool` on linked Mac `macID`, which must still be one this Mac may reach.
    func runOnPeer(_ tool: String, argumentsJSON: String, macID: UUID) async throws -> AgentPeerReply
    func activeTabID() async -> UUID?
    func openTab(url: URL, background: Bool) async throws -> AgentTabSummary
    func openBackgroundTab(url: URL) async throws -> AgentTabSummary
    /// Opens `url` for another device, which reaches only the person's tabs, as one of them behind what they look at.
    func openTabForDevice(url: URL) async throws -> AgentTabSummary
    func closeTab(id: UUID) async -> Bool
    func focusTab(id: UUID) async -> Bool
    func switchEngine(tabID: UUID, compatibility: Bool) async -> Bool
    func navigate(tabID: UUID, action: String, url: URL?) async throws -> AgentTabSummary
    func snapshot(tabID: UUID, interactiveOnly: Bool, showHidden: Bool, selector: String?) async throws
        -> AgentSnapshotResult
    func snapshot(tabID: UUID, interactiveOnly: Bool, showHidden: Bool, selector: String?, rootRef: String?)
        async throws -> AgentSnapshotResult
    /// The outline this agent was last shown of the document `tabID` still shows, without looking at the page again. Its
    /// refs are refused as stale if another agent has outlined the page since.
    func cachedSnapshot(for tabID: UUID) async -> AgentTabOutline?
    func readPage(tabID: UUID) async throws -> AgentPageReadResult
    func readPage(tabID: UUID, options: AgentPageReadOptions) async throws -> AgentPageReadResult
    func transcript(tabID: UUID, language: String?, offset: Int, maxChars: Int) async throws -> PageTranscript
    /// The tab's media, and what is said in the main one around a moment, without playing, seeking or showing anything.
    func mediaMoment(tabID: UUID, _ request: PageMediaMoment.Request) async throws -> PageMediaMoment
    /// What the tab's main video shows now, cut to it, with every secret on the page covered as in `picture`.
    func videoFrame(tabID: UUID) async throws -> BrowserPagePicture
    /// Multi-frame timestamped storyboard contact sheet when eligible, falling back to `videoFrame`.
    func videoStoryboard(
        tabID: UUID, aroundSeconds: Double?, windowSeconds: Double, storyboardFrames: Int?
    ) async throws -> BrowserMediaStoryboard
    /// Bounded on-device speech transcription fallback when page captions are unavailable.
    func transcribeMediaAudioFallback(
        tabID: UUID, aroundSeconds: Double?, windowSeconds: Double, language: String?, maxChars: Int
    ) async throws -> BrowserMediaAudioTranscript?
    func show(_ target: AgentShowTarget, tabID: UUID) async throws -> PageShowOutcome
    func openHiddenCopy(of url: URL, like source: UUID?) async throws -> AgentTabSummary
    /// The search page address the person's default search engine opens for `query`, or nil when unavailable.
    func searchAddress(for query: String) async -> URL?
    func act(tabID: UUID, ref: String, action: String, text: String?) async throws -> AgentActResult
    func act(tabID: UUID, ref: String, action: String, text: String?, clearFirst: Bool) async throws -> AgentActResult
    func act(tabID: UUID, ref: String, action: String, text: String?, clearFirst: Bool, expectedGeneration: Int?)
        async throws -> AgentActResult
    func act(
        tabID: UUID, ref: String, action: String, text: String?, clearFirst: Bool, expectedGeneration: Int?,
        place: AgentActPlace
    ) async throws -> AgentActResult
    func ref(at point: CGPoint?, tabID: UUID) async throws -> PageRef
    /// The one visible element `query` names, as it is now.
    func resolveRef(_ query: AgentElementQuery, in tabID: UUID) async throws -> PageRef
    func pageQuestion(tabID: UUID) async -> String?
    func menuCommands(tabID: UUID?) async throws -> [AgentMenuCommand]
    func runMenuCommand(_ name: String, tabID: UUID?) async throws
    func library(_ list: String, matching query: String, offset: Int, limit: Int) async throws -> String
    func savePDF(tabID: UUID) async throws -> URL
    func waitForNavigationSettle(tabID: UUID, timeoutMs: Int) async
    func screenshot(tabID: UUID, annotated: Bool) async throws -> Data
    func screenshot(tabID: UUID, annotated: Bool, fullPage: Bool) async throws -> Data
    func picture(tabID: UUID, fullPage: Bool, ref: String?, selector: String?) async throws -> BrowserPagePicture
    func picture(
        tabID: UUID, fullPage: Bool, ref: String?, selector: String?, viewportWidth: Int?, colorScheme: String?
    ) async throws -> BrowserPagePicture
    func evaluateReadOnly(tabID: UUID, expression: String) async throws -> String
    func listSpaces() async -> [AgentSpaceSummary]
    var offersUndo: Bool { get async }
    func offerUndo(ofForgetting note: String, bringingBack: @escaping @Sendable () async throws -> Void) async
    func spaceContents(of space: String, includingChats: Bool) async throws -> AgentSpaceContents?
    func spaceToShare() async -> AgentSpaceSummary?
    func setUpSpace(
        _ changes: SpaceSetupChanges,
        remember: @Sendable (UUID) async throws -> (note: SpaceSetupReport.Item, forget: @Sendable () async -> Void)?
    ) async throws -> SpaceSetupReport
    func controlAdBlocker(action: String, values: [String]) async throws -> String
    func evaluateScript(tabID: UUID, expression: String) async throws -> String
    func evaluateScript(tabID: UUID, expression: String, inPageWorld: Bool) async throws -> String
    /// Fails closed if the tab's live committed origin no longer equals `expectedOrigin` when non-nil.
    func evaluateScript(tabID: UUID, expression: String, inPageWorld: Bool, expectedOrigin: String?) async throws
        -> String
    /// Never exposes Private, locked, or other Spaces' data.
    func recall(query: String, sources: Set<RecallHit.Source>, access: MemoryAccessContext, limit: Int) async
        -> [[RecallHit]]
    /// Searches visited browser history by title, address, and day. Never exposes Private or locked Spaces, or when
    /// Activity Watcher is disabled.
    func searchBrowserHistory(
        query: String, since: Date?, limit: Int, access: MemoryAccessContext
    ) async -> [AgentHistoryEntry]
    func consoleEntries(tabID: UUID, level: AgentConsoleLevel?, limit: Int, clear: Bool) async throws
        -> [AgentConsoleEntry]
    func networkEntries(tabID: UUID, statusMin: Int?, urlContains: String?, limit: Int, clear: Bool) async throws
        -> [AgentNetworkEntry]
    func inspectElement(tabID: UUID, ref: String?, selector: String?, x: Double?, y: Double?) async throws
        -> PageDevToolsInspection
    func newDevErrors(for tabID: UUID) async -> [String]
    func computerAction(action: String, arguments: [String: JSONValue]) async throws -> String
    func computerTarget(action: BrowserComputerAction, arguments: [String: JSONValue]) async throws -> ComputerTarget?
    func grantComputerPermission(_ permission: ComputerPermission) async -> Bool
    func showComputerUse(_ use: ComputerUse) async
    func endComputerUse(chatID: UUID) async
    /// Never returns secrets.
    func loginList(tabID: UUID) async throws -> VaultLoginResponse
    /// Never returns secrets.
    func loginFill(tabID: UUID, id: UUID, allowed: Bool) async throws -> VaultLoginResponse
    /// Shows the live tab to the person with a reason without reloading it.
    func showToPerson(tabID: UUID, reason: String?) async throws -> UUID
    /// Never returns the generated password.
    func vaultNewPassword(tabID: UUID, account: String?) async throws -> VaultFillResult
    /// Internal Ask self-diagnosis: returns sanitized state, ad-block dry-run explanations,
    /// settings projections, human-only action cards, and single-use repair proposals.
    func diagnoseOhm(_ request: AgentDiagnoseRequest, access: MemoryAccessContext) async throws -> AgentDiagnoseReport
    /// Applies a confirmed, single-use repair proposal after revalidating target state.
    func applyOhmRepair(_ proposal: AgentRepairProposal, access: MemoryAccessContext) async throws -> AgentRepairOutcome
    /// Reverts a previous Ohm repair recorded in `OhmDiagnosticJournal`.
    func undoOhmRepair(_ record: OhmRepairRecord, access: MemoryAccessContext) async throws -> AgentRepairOutcome
}

// MARK: - Default Implementations

extension OhmBrowserBridge {
    public func takenOutTabs() async -> Set<UUID> { [] }
    public func peerMacs() async -> [AgentPeerMac] { [] }
    public func runOnPeer(_ tool: String, argumentsJSON: String, macID: UUID) async throws -> AgentPeerReply {
        throw BrowserBridgeError.unsupportedAction("Tabs on another Mac can't be reached from here.")
    }
    public func computerAction(action: String, arguments: [String: JSONValue]) async throws -> String {
        throw BrowserBridgeError.unsupportedAction("computer(\(action))")
    }
    public func loginList(tabID: UUID) async throws -> VaultLoginResponse {
        throw BrowserBridgeError.unsupportedAction("browser_login")
    }
    public func loginFill(tabID: UUID, id: UUID, allowed: Bool) async throws -> VaultLoginResponse {
        throw BrowserBridgeError.unsupportedAction("browser_login")
    }
    public func showToPerson(tabID: UUID, reason: String?) async throws -> UUID { tabID }
    public func vaultNewPassword(tabID: UUID, account: String?) async throws -> VaultFillResult {
        throw BrowserBridgeError.unsupportedAction("vault_new_password")
    }
    public func diagnoseOhm(_ request: AgentDiagnoseRequest, access: MemoryAccessContext) async throws
        -> AgentDiagnoseReport
    {
        _ = access
        throw BrowserBridgeError.unsupportedAction("ohm_diagnose(\(request.scope))")
    }
    public func applyOhmRepair(_ proposal: AgentRepairProposal, access: MemoryAccessContext) async throws
        -> AgentRepairOutcome
    {
        _ = access
        throw BrowserBridgeError.unsupportedAction("ohm_repair(\(proposal.actionKind.rawValue))")
    }
    public func undoOhmRepair(_ record: OhmRepairRecord, access: MemoryAccessContext) async throws -> AgentRepairOutcome
    {
        _ = access
        throw BrowserBridgeError.unsupportedAction("ohm_repair(undo:\(record.actionKind))")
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
    public func recall(query: String, sources: Set<RecallHit.Source>, access: MemoryAccessContext, limit: Int) async
        -> [[RecallHit]]
    { [] }
    public func searchBrowserHistory(
        query: String, since: Date?, limit: Int, access: MemoryAccessContext
    ) async -> [AgentHistoryEntry] { [] }
    public func screenshot(tabID: UUID, annotated: Bool, fullPage: Bool) async throws -> Data {
        try await screenshot(tabID: tabID, annotated: annotated)
    }
    public func picture(tabID: UUID, fullPage: Bool, ref: String?, selector: String?) async throws
        -> BrowserPagePicture
    {
        throw AgentDispatchError.invalidArguments("This browser makes no pictures to show.")
    }
    public func picture(
        tabID: UUID, fullPage: Bool, ref: String?, selector: String?, viewportWidth: Int?, colorScheme: String?
    ) async throws -> BrowserPagePicture {
        if viewportWidth != nil || colorScheme != nil {
            throw BrowserBridgeError.unsupportedAction(
                "Responsive or color-scheme screenshots are not supported by this bridge.")
        }
        return try await picture(tabID: tabID, fullPage: fullPage, ref: ref, selector: selector)
    }
    public func consoleEntries(tabID: UUID, level: AgentConsoleLevel?, limit: Int, clear: Bool) async throws
        -> [AgentConsoleEntry]
    { throw BrowserBridgeError.unsupportedAction("consoleEntries") }
    public func networkEntries(tabID: UUID, statusMin: Int?, urlContains: String?, limit: Int, clear: Bool) async throws
        -> [AgentNetworkEntry]
    { throw BrowserBridgeError.unsupportedAction("networkEntries") }
    public func inspectElement(tabID: UUID, ref: String?, selector: String?, x: Double?, y: Double?) async throws
        -> PageDevToolsInspection
    { throw BrowserBridgeError.unsupportedAction("browser_inspect") }
    public func newDevErrors(for tabID: UUID) async -> [String] { [] }
    public func readPage(tabID: UUID, options: AgentPageReadOptions) async throws -> AgentPageReadResult {
        try await readPage(tabID: tabID)
    }
    public func transcript(tabID: UUID, language: String?, offset: Int, maxChars: Int) async throws -> PageTranscript {
        throw BrowserBridgeError.unsupportedAction("transcript")
    }
    public func mediaMoment(tabID: UUID, _ request: PageMediaMoment.Request) async throws -> PageMediaMoment {
        throw BrowserBridgeError.unsupportedAction("mediaMoment")
    }
    public func videoFrame(tabID: UUID) async throws -> BrowserPagePicture {
        throw BrowserBridgeError.unsupportedAction("videoFrame")
    }
    public func videoStoryboard(
        tabID: UUID, aroundSeconds: Double?, windowSeconds: Double, storyboardFrames: Int?
    ) async throws -> BrowserMediaStoryboard {
        let frame = try await videoFrame(tabID: tabID)
        return BrowserMediaStoryboard(picture: frame, frameCount: 1, timestamps: aroundSeconds.map { [$0] } ?? [])
    }
    public func transcribeMediaAudioFallback(
        tabID: UUID, aroundSeconds: Double?, windowSeconds: Double, language: String?, maxChars: Int
    ) async throws -> BrowserMediaAudioTranscript? { nil }
    public func show(_ target: AgentShowTarget, tabID: UUID) async throws -> PageShowOutcome {
        throw BrowserBridgeError.unsupportedAction("show")
    }
    public func openHiddenCopy(of url: URL, like source: UUID?) async throws -> AgentTabSummary {
        throw BrowserBridgeError.unsupportedAction("openHiddenCopy")
    }
    public func searchAddress(for query: String) async -> URL? { nil }
    public func openBackgroundTab(url: URL) async throws -> AgentTabSummary {
        try await openTab(url: url, background: true).asBackgroundAgentTab()
    }
    public func openTabForDevice(url: URL) async throws -> AgentTabSummary {
        try await openTab(url: url, background: true)
    }
    public func navigate(tabID: UUID, action: String, url: URL?) async throws -> AgentTabSummary {
        throw BrowserBridgeError.unsupportedAction("navigate(\(action))")
    }
    public func snapshot(tabID: UUID, interactiveOnly: Bool, showHidden: Bool, selector: String?, rootRef: String?)
        async throws -> AgentSnapshotResult
    {
        try await snapshot(tabID: tabID, interactiveOnly: interactiveOnly, showHidden: showHidden, selector: selector)
    }
    public func cachedSnapshot(for tabID: UUID) async -> AgentTabOutline? { nil }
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
    public func act(
        tabID: UUID, ref: String, action: String, text: String?, clearFirst: Bool, expectedGeneration: Int?,
        place: AgentActPlace
    ) async throws -> AgentActResult {
        guard place == AgentActPlace() else { throw BrowserBridgeError.unsupportedAction(action) }
        return try await act(
            tabID: tabID, ref: ref, action: action, text: text, clearFirst: clearFirst,
            expectedGeneration: expectedGeneration)
    }
    public func ref(at point: CGPoint?, tabID: UUID) async throws -> PageRef {
        throw BrowserBridgeError.unsupportedAction("act at a point")
    }
    public func resolveRef(_ query: AgentElementQuery, in tabID: UUID) async throws -> PageRef {
        throw BrowserBridgeError.unsupportedAction(
            "Resolving elements by selector, role, or name is not supported here.")
    }
    public func pageQuestion(tabID: UUID) async -> String? { nil }
    public func pageLoadNote(tabID: UUID) async -> String? { nil }
    public func menuCommands(tabID: UUID?) async throws -> [AgentMenuCommand] {
        throw BrowserBridgeError.unsupportedAction("browser_menu")
    }
    public func runMenuCommand(_ name: String, tabID: UUID?) async throws {
        throw BrowserBridgeError.unsupportedAction("browser_menu")
    }
    public func library(_ list: String, matching query: String, offset: Int, limit: Int) async throws -> String {
        throw BrowserBridgeError.unsupportedAction("browser_menu")
    }
    public func savePDF(tabID: UUID) async throws -> URL { throw BrowserBridgeError.unsupportedAction("savePDF") }
    public func waitForNavigationSettle(tabID: UUID, timeoutMs: Int) async {}
    public func listSpaces() async -> [AgentSpaceSummary] { [] }
    public var offersUndo: Bool { get async { false } }
    public func offerUndo(ofForgetting note: String, bringingBack: @escaping @Sendable () async throws -> Void) async {}
    public func spaceToShare() async -> AgentSpaceSummary? { nil }
    public func spaceContents(of space: String, includingChats: Bool) async throws -> AgentSpaceContents? {
        throw BrowserBridgeError.unsupportedAction("browser_spaces")
    }
    public func setUpSpace(
        _ changes: SpaceSetupChanges,
        remember: @Sendable (UUID) async throws -> (note: SpaceSetupReport.Item, forget: @Sendable () async -> Void)?
    ) async throws -> SpaceSetupReport {
        throw BrowserBridgeError.unsupportedAction("browser_spaces")
    }
    public func controlAdBlocker(action: String, values: [String]) async throws -> String {
        throw BrowserBridgeError.unsupportedAction("browser_adblock")
    }
}
