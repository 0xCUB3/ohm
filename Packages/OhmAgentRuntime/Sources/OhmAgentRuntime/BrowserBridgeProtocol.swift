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
    /// A hidden copy an agent explores: in no window, tab list or history, silent, and gone when its work ends.
    public let isHiddenCopy: Bool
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
        isHiddenCopy: Bool = false,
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
        self.isHiddenCopy = isHiddenCopy
        self.copiedURLString = copiedURLString
    }

    private enum CodingKeys: String, CodingKey {
        case id, title, urlString, isPrivate, isActive, isBackground, engine
        case spaceID, spaceName, splitSide, isPinned, isMuted, isPlayingAudio, customTitle, isAgentTab
        case isHiddenCopy, copiedURLString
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
        self.isHiddenCopy = try c.decodeIfPresent(Bool.self, forKey: .isHiddenCopy) ?? false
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
            (isAgentTab, .isAgentTab), (isHiddenCopy, .isHiddenCopy),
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
            isHiddenCopy: isHiddenCopy,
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
    /// The `offset` that reads on, when the page is longer than this part.
    public let nextOffset: Int?
    /// Whether the read began at the address's `#fragment` rather than the top.
    public let startsAtFragment: Bool?
    /// The page's videos and audio as they are now, the main one first.
    public let media: [PageMediaItem]?
    /// What the page says about itself: description, author, dates.
    public let metadata: [String: String]?

    public init(
        title: String, url: String, paragraphs: [String], links: [AgentPageLink], nextOffset: Int? = nil,
        startsAtFragment: Bool = false, media: [PageMediaItem] = [], metadata: [String: String] = [:]
    ) {
        self.title = title
        self.url = url
        self.paragraphs = paragraphs
        self.links = links
        self.nextOffset = nextOffset
        self.startsAtFragment = startsAtFragment ? true : nil
        self.media = media.isEmpty ? nil : media
        self.metadata = metadata.isEmpty ? nil : metadata
    }
}

/// Which part of a page a read asks for.
public struct AgentPageReadOptions: Sendable, Hashable {
    public var offset = 0
    /// Nil for the usual length.
    public var maxChars: Int?
    /// Also what the page holds but keeps folded or hidden.
    public var includesHidden = false
    /// From the top even when the address has a `#fragment`.
    public var fromTop = false

    public init() {}
}

/// Where the person asked to be taken in a page.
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
        self.ok = ok
        self.ref = ref
        self.action = action
        self.detail = detail
    }
}

/// Where in the page an action goes, when a ref alone doesn't say.
public struct AgentActPlace: Sendable, Equatable {
    /// The point of the viewport it starts at, in place of the middle of its ref.
    public var at: CGPoint?
    /// Where a drag ends: a point, or another ref.
    public var to: CGPoint?
    public var toRef: String?
    /// What was found there, or with the keyboard, when the action named no ref.
    var found: PageRef?

    public init(at: CGPoint? = nil, to: CGPoint? = nil, toRef: String? = nil) {
        self.at = at
        self.to = to
        self.toRef = toRef
    }
}

/// One thing Ohm's own menus do, as `browser_menu` lists it.
public struct AgentMenuCommand: Sendable, Codable, Hashable {
    public let name: String
    public let title: String
    public let isOn: Bool?
    /// Closes, clears or deletes something, so it can lose what the person has.
    public let isDestructive: Bool

    public init(name: String, title: String, isOn: Bool? = nil, isDestructive: Bool = false) {
        self.name = name
        self.title = title
        self.isOn = isOn
        self.isDestructive = isDestructive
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

public enum BrowserBridgeError: Error, Sendable, Equatable {
    case tabNotFound(UUID)
    case noActiveTab
    case unsupportedAction(String)
    case navigationFailed(String)
    case scriptError(String)
}

extension BrowserBridgeError: LocalizedError, CustomStringConvertible {
    /// What an agent is told, in words it can act on.
    public var description: String {
        switch self {
        case .tabNotFound(let id): "There is no tab \(id.uuidString)."
        case .noActiveTab: "No tab is open."
        // Some name only the action.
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
    case apps, windows, open, tree, click, type, key, scroll, drag, set, select, menu, read, wait, screenshot, steps

    /// Reads never change another app, so they run without asking once computer use is on.
    public var isReadOnly: Bool {
        switch self {
        case .apps, .windows, .tree, .read, .wait, .screenshot: true
        case .open, .click, .type, .key, .scroll, .drag, .set, .select, .menu, .steps: false
        }
    }

    /// Whether its `text` ends up in the app.
    var entersText: Bool { self == .type || self == .set }

    /// The known arguments of `raw`, checked and normalized: `modifiers` as `command`, `shift`, `option`, `control` or
    /// `fn`. Every action on one app must name it by `app` or `bundleId`, so approvals and refusals say which app they
    /// cover.
    public func validatedArguments(_ raw: [String: JSONValue]) throws -> [String: JSONValue] {
        // No apostrophes: Swift escapes them in the error text, and clients then show the raw enum case.
        func invalid(_ message: String) -> AgentDispatchError { .invalidArguments("computer \(rawValue): \(message)") }
        var out: [String: JSONValue] = [:]
        let given = raw.filter { $0.value != .null }

        for name in ["app", "bundleId", "ref", "toRef", "key", "text"] {
            guard let value = given[name] else { continue }
            guard let string = value.stringValue else { throw invalid("`\(name)` must be a string") }
            let kept = name == "text" ? string : string.trimmingCharacters(in: .whitespacesAndNewlines)
            // Setting a field to nothing empties it.
            if !kept.isEmpty || name == "text" && (self == .set || given["replace"]?.boolValue == true) {
                out[name] = .string(kept)
            }
        }
        for (name, known) in [
            ("button", ["left", "right"]), ("direction", ["up", "down", "left", "right", "top", "bottom"]),
        ] {
            guard let value = given[name] else { continue }
            guard let string = value.stringValue?.lowercased(), known.contains(string) else {
                throw invalid("`\(name)` must be one of \(known.joined(separator: ", "))")
            }
            out[name] = .string(string)
        }
        for (name, range) in [
            ("pid", 1...Int(Int32.max)), ("windowId", 1...Int(UInt32.max)), ("depth", 1...Int.max),
            ("maxNodes", 1...Int.max), ("count", 1...3),
        ] {
            guard let value = given[name] else { continue }
            guard let number = value.intValue, range.contains(number) else {
                throw invalid("`\(name)` must be a whole number from \(range.lowerBound)")
            }
            out[name] = .number(Double(number))
        }
        for name in ["x", "y", "toX", "toY", "pages", "seconds"] {
            guard let value = given[name] else { continue }
            guard let number = value.doubleValue, number.isFinite else { throw invalid("`\(name)` must be a number") }
            out[name] = .number(number)
        }
        if let value = given["region"] {
            let sides = value.arrayValue?.compactMap(\.doubleValue).filter(\.isFinite) ?? []
            guard sides.count == 4, sides[2] > 0, sides[3] > 0 else {
                throw invalid("`region` must be x, y, width and height in the last picture")
            }
            out["region"] = .array(sides.map(JSONValue.number))
        }
        if let value = given["path"] {
            // "File > Save As" says the same as the list.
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

        for name in ["front", "full", "nodes", "picture", "inPicture", "replace", "gone"] {
            guard let value = given[name] else { continue }
            guard value.boolValue != nil else { throw invalid("`\(name)` must be true or false") }
            out[name] = value
        }

        if self != .apps, self != .windows, out["app"] == nil, out["bundleId"] == nil {
            throw invalid("needs `app` or `bundleId`")
        }
        switch self {
        case .click where !Self.hasPlace(out), .drag where !Self.hasPlace(out):
            throw invalid("needs `ref`, or both `x` and `y`")
        case .drag where !Self.hasPlace(out, "toRef", "toX", "toY"):
            throw invalid("needs `toRef`, or both `toX` and `toY`")
        case .type where out["text"] == nil, .set where out["text"] == nil:
            throw invalid("needs `text`")
        case .set where out["ref"] == nil:
            throw invalid("needs `ref`")
        case .scroll where out["ref"] == nil && out["direction"] == nil:
            throw invalid("needs a `ref` to bring into view, or a `direction`")
        case .key where out["key"] == nil:
            throw invalid("needs `key`")
        case .steps:
            out["steps"] = .array(try Self.validatedSteps(given["steps"], of: out))
            return out
        default:
            return out
        }
    }

    private static func hasPlace(
        _ arguments: [String: JSONValue], _ ref: String = "ref", _ x: String = "x", _ y: String = "y"
    ) -> Bool {
        arguments[ref] != nil || arguments[x] != nil && arguments[y] != nil
    }

    /// What the person is asked to allow, from validated arguments.
    /// `name` is what the control says that a click presses.
    func approvalSummary(_ arguments: [String: JSONValue], pressing name: String? = nil) -> String {
        func string(_ name: String) -> String? { arguments[name]?.stringValue }
        // Both names when both are given, so a misleading `app` can't hide the bundle the action reaches.
        let app = [string("app"), string("bundleId")].compactMap { $0 }.joined(separator: " – ")
        let point = [arguments["x"], arguments["y"]].compactMap { $0?.doubleValue }.map { String(format: "%g", $0) }
        let place = name.map { "“\($0.prefix(80))”" } ?? string("ref") ?? point.joined(separator: ", ")
        let text = string("text").map { "“\($0.prefix(200))\($0.count > 200 ? "…" : "")”" } ?? ""
        switch self {
        case .click:
            return "Click \(place) in \(app)"
        case .drag:
            return "Drag \(place) in \(app)"
        case .type:
            return "Type \(text) in \(app)"
        case .set:
            return "Set \(place) to \(text) in \(app)"
        case .select:
            return "Select \(text.isEmpty ? place : text) in \(app)"
        case .scroll:
            return "Scroll in \(app)"
        case .menu:
            let path = arguments["path"]?.arrayValue?.compactMap(\.stringValue) ?? []
            return path.isEmpty ? "Read the menus of \(app)" : "Choose \(path.joined(separator: " > ")) in \(app)"
        case .key:
            let modifiers = arguments["modifiers"]?.arrayValue?.compactMap(\.stringValue) ?? []
            return "Press \((modifiers + [string("key") ?? ""]).joined(separator: "+")) in \(app)"
        case .open:
            return "Open \(app)"
        case .steps:
            return "Take \(arguments["steps"]?.arrayValue?.count ?? 0) steps in \(app)"
        case .apps, .windows, .tree, .read, .wait, .screenshot:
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
    /// Can run commands or change security settings: every action asks unless the person lets agents run commands.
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
    /// The tabs the agent may know of, which leaves out those the person took out of the chat.
    func listTabs(includePrivate: Bool) async -> [AgentTabSummary]
    /// The tabs the person took out of the chat now, which the agent doesn't read until they put them back.
    func takenOutTabs() async -> Set<UUID>
    func activeTabID() async -> UUID?
    func openTab(url: URL, background: Bool) async throws -> AgentTabSummary
    func openBackgroundTab(url: URL) async throws -> AgentTabSummary
    func closeTab(id: UUID) async -> Bool
    func focusTab(id: UUID) async -> Bool
    func switchEngine(tabID: UUID, compatibility: Bool) async -> Bool
    func navigate(tabID: UUID, action: String, url: URL?) async throws -> AgentTabSummary
    func snapshot(tabID: UUID, interactiveOnly: Bool, showHidden: Bool, selector: String?) async throws
        -> AgentSnapshotResult
    func snapshot(tabID: UUID, interactiveOnly: Bool, showHidden: Bool, selector: String?, rootRef: String?)
        async throws -> AgentSnapshotResult
    func readPage(tabID: UUID) async throws -> AgentPageReadResult
    /// Reads part of the page. Like every read here it never scrolls, focuses, selects, opens or clicks anything.
    func readPage(tabID: UUID, options: AgentPageReadOptions) async throws -> AgentPageReadResult
    /// The captions of the page's main media, from the tracks it offers, without turning one on.
    func transcript(tabID: UUID, language: String?, offset: Int, maxChars: Int) async throws -> PageTranscript
    /// Takes the person to a place in a tab, smoothly and where they can see it, stopping if they touch the page.
    func show(_ target: AgentShowTarget, tabID: UUID) async throws -> PageShowOutcome
    /// Opens `url` where nobody sees or hears it, in the profile and Space of `source` or of the tab shown. Every other
    /// call takes its ID; it closes with `closeTab` and otherwise with the work that opened it.
    func openHiddenCopy(of url: URL, like source: UUID?) async throws -> AgentTabSummary
    func act(tabID: UUID, ref: String, action: String, text: String?) async throws -> AgentActResult
    func act(tabID: UUID, ref: String, action: String, text: String?, clearFirst: Bool) async throws -> AgentActResult
    func act(tabID: UUID, ref: String, action: String, text: String?, clearFirst: Bool, expectedGeneration: Int?)
        async throws -> AgentActResult
    /// Acts at a place of its own in the page: a point, or from one place to another. `accept` and `dismiss` answer the
    /// dialog the page shows.
    func act(
        tabID: UUID, ref: String, action: String, text: String?, clearFirst: Bool, expectedGeneration: Int?,
        place: AgentActPlace
    ) async throws -> AgentActResult
    /// The ref of what is at `point` of the viewport, or of what has the keyboard, made for it when the last outline
    /// doesn't list it.
    func ref(at point: CGPoint?, tabID: UUID) async throws -> PageRef
    /// What the dialog the page shows says, or nil when it shows none.
    func pageQuestion(tabID: UUID) async -> String?
    /// What Ohm's menus do now for `tabID`, or the tab shown.
    func menuCommands(tabID: UUID?) async throws -> [AgentMenuCommand]
    /// Runs one of them, bringing its tab forward first.
    func runMenuCommand(_ name: String, tabID: UUID?) async throws
    /// The person's `downloads`, `history` or `saved` pages as JSON, newest first, that hold every word of `query`.
    func library(_ list: String, matching query: String, offset: Int, limit: Int) async throws -> String
    /// Saves the page as a PDF in the person's Downloads folder and answers where.
    func savePDF(tabID: UUID) async throws -> URL
    /// Called after a click/press/submit settle; returns once an in-flight navigation finishes or `timeoutMs` elapses.
    func waitForNavigationSettle(tabID: UUID, timeoutMs: Int) async
    func screenshot(tabID: UUID, annotated: Bool) async throws -> Data
    /// `fullPage` captures the whole document rather than the viewport.
    func screenshot(tabID: UUID, annotated: Bool, fullPage: Bool) async throws -> Data
    func evaluateReadOnly(tabID: UUID, expression: String) async throws -> String
    func listSpaces() async -> [AgentSpaceSummary]
    /// Whether the person has a window here that can take back what an agent did.
    var offersUndo: Bool { get async }
    /// Says in the person's window that `note` left the memory, with a way back.
    func offerUndo(ofForgetting note: String, bringingBack: @escaping @Sendable () async throws -> Void) async
    /// The Space with this ID or name, or nil when there is none. Throws for one out of the agent's reach.
    func spaceContents(of space: String, includingChats: Bool) async throws -> AgentSpaceContents?
    /// The Space a new one shares its sign-ins with unless told not to: the one the agent works in, while it is open.
    func spaceToShare() async -> AgentSpaceSummary?
    /// Makes `changes` without moving the person to them, and offers to take them back. `remember` keeps the setup's note
    /// in the Space and answers what forgets it.
    func setUpSpace(
        _ changes: SpaceSetupChanges,
        remember: @Sendable (UUID) async throws -> (note: SpaceSetupReport.Item, forget: @Sendable () async -> Void)?
    ) async throws -> SpaceSetupReport
    /// Free-form JavaScript for `browser_evaluate`; the dispatcher has already applied the origin and Private Space policy.
    func evaluateScript(tabID: UUID, expression: String) async throws -> String
    /// `inPageWorld` runs the script among the page's own scripts, which editors such as CodeMirror need, rather than
    /// in the isolated agent world.
    func evaluateScript(tabID: UUID, expression: String, inPageWorld: Bool) async throws -> String
    /// Same as `evaluateScript(tabID:expression:inPageWorld:)`, failing closed if the tab's live committed origin
    /// no longer equals `expectedOrigin` when non-nil.
    func evaluateScript(tabID: UUID, expression: String, inPageWorld: Bool, expectedOrigin: String?) async throws
        -> String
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
    /// Runs one `BrowserComputerAction` on apps outside Ohm and returns a JSON object or array as text. The dispatcher
    /// has already checked the computer use setting, Private Space, approval and `arguments`; the bridge resolves the
    /// target app, refuses a `pid` or `windowId` that isn't that app's, and applies `BrowserComputerAppProtection` to
    /// the app it resolved. `screenshot` returns `base64PNG` or `base64JPEG`, which the dispatcher saves as a file.
    func computerAction(action: String, arguments: [String: JSONValue]) async throws -> String
    /// The app `arguments` name, as it is now, and what `action` would reach there; nil when the bridge can't tell.
    func computerTarget(action: BrowserComputerAction, arguments: [String: JSONValue]) async throws -> ComputerTarget?
    /// Walks the person through giving Ohm `permission`, and answers once they did, or closed the way there.
    func grantComputerPermission(_ permission: ComputerPermission) async -> Bool
    /// Tells the person, before each action, that an agent is using an app.
    func showComputerUse(_ use: ComputerUse) async
    func endComputerUse(chatID: UUID) async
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
    /// The saved sign-in to use in a tab: the account the person named, the only one, or the one used last.
    func vaultCredential(tabID: UUID, account: String?, kind: VaultUse.Kind) async throws -> UUID
    /// Makes, saves and fills a strong password in a sign-up or change form. Never returns it.
    func vaultNewPassword(tabID: UUID, account: String?) async throws -> VaultFillResult
}

extension OhmBrowserBridge {
    public func takenOutTabs() async -> Set<UUID> { [] }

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

    public func vaultCredential(tabID: UUID, account: String?, kind: VaultUse.Kind) async throws -> UUID {
        throw BrowserBridgeError.unsupportedAction("vault")
    }

    public func vaultNewPassword(tabID: UUID, account: String?) async throws -> VaultFillResult {
        throw BrowserBridgeError.unsupportedAction("vault_new_password")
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

    public func readPage(tabID: UUID, options: AgentPageReadOptions) async throws -> AgentPageReadResult {
        try await readPage(tabID: tabID)
    }

    public func transcript(tabID: UUID, language: String?, offset: Int, maxChars: Int) async throws -> PageTranscript {
        throw BrowserBridgeError.unsupportedAction("transcript")
    }

    public func show(_ target: AgentShowTarget, tabID: UUID) async throws -> PageShowOutcome {
        throw BrowserBridgeError.unsupportedAction("show")
    }

    public func openHiddenCopy(of url: URL, like source: UUID?) async throws -> AgentTabSummary {
        throw BrowserBridgeError.unsupportedAction("openHiddenCopy")
    }

    public func openBackgroundTab(url: URL) async throws -> AgentTabSummary {
        try await openTab(url: url, background: true).asBackgroundAgentTab()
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

    public func pageQuestion(tabID: UUID) async -> String? { nil }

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

    public func listSpaces() async -> [AgentSpaceSummary] {
        []
    }

    public var offersUndo: Bool { get async { false } }

    public func offerUndo(
        ofForgetting note: String, bringingBack: @escaping @Sendable () async throws -> Void
    ) async {}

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
}
