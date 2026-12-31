import CoreGraphics
import Foundation
import OhmCore

// MARK: - Shared Types

/// A rectangle in screen points (top-left origin), encoded as plain numbers.
public struct ComputerBounds: Codable, Sendable, Hashable {
    // MARK: - Variables

    public let x: Double
    public let y: Double
    public let width: Double
    public let height: Double

    public var rect: CGRect { CGRect(x: x, y: y, width: width, height: height) }

    // MARK: - Initializers

    public init(_ rect: CGRect) {
        x = rect.minX.rounded()
        y = rect.minY.rounded()
        width = max(0, rect.width.rounded())
        height = max(0, rect.height.rounded())
    }
}

/// What the agent's pointer mark shows over a window or page.
public enum ComputerGesture: String, Sendable {
    case press, type, move
}

public enum ComputerDirection: String, Sendable {
    case up, down, left, right, top, bottom
}

/// An action inside `computer` `act`.
public enum BrowserComputerActKind: String, Sendable, Codable, Hashable, CaseIterable {
    case click, type, key, set, select, scroll, drag, menu, show

    public var entersText: Bool { self == .type || self == .set }
}

/// Whether an action was sent or refused before sending. The returned outline shows what changed.
public enum ComputerEffect: String, Sendable, Codable, Equatable {
    case sent, refused
}

/// A single control in a window's outline. Password field values are never read or stored.
public struct ComputerNode: Codable, Sendable, Hashable {
    // MARK: - Variables

    public let ref: String
    public let depth: Int
    public let role: String
    public let name: String?
    public let value: String?
    public let enabled: Bool?
    public let focused: Bool?
    public let secure: Bool?
    public let bounds: ComputerBounds?
    /// Ancestor role/name tags for one-shot re-finding when a ref disappears.
    public let parentPath: [String]?
    /// Off-screen rows skipped so huge tables stay fast.
    public let hiddenRows: Int?

    // MARK: - Initializers

    public init(
        ref: String, depth: Int, role: String, name: String? = nil, value: String? = nil,
        enabled: Bool? = nil, focused: Bool? = nil, secure: Bool? = nil, bounds: ComputerBounds? = nil,
        parentPath: [String]? = nil, hiddenRows: Int? = nil
    ) {
        self.ref = ref
        self.depth = depth
        self.role = role
        self.name = name.map { ComputerSecrets.redactText($0) }
        let isField = ["AXTextField", "AXTextArea", "AXComboBox"].contains(role)
        self.value =
            secure == true ? nil : value.map { ComputerSecrets.redactText($0, fieldName: name, isField: isField) }
        self.enabled = enabled
        self.focused = focused
        self.secure = secure
        self.bounds = bounds
        self.parentPath = parentPath
        self.hiddenRows = hiddenRows
    }

    /// Signature used to keep refs stable and re-find a moved control once.
    public var identity: String {
        let label = name ?? ""
        let path = (parentPath ?? []).joined(separator: "/")
        return "\(role)|\(label)|\(path)"
    }

    /// Short role name for compact outlines.
    public var shortRole: String {
        role.hasPrefix("AX") ? String(role.dropFirst(2)).lowercased() : role.lowercased()
    }

    /// Single-line description; app text can never inject a fake ref line.
    public func outlineLine(prefix: String = "") -> String {
        var parts = ["\(prefix)\(ref) \(shortRole)"]
        if let name, !name.isEmpty { parts.append("\"\(Self.oneLine(name))\"") }
        if secure == true {
            parts.append("[secure]")
        } else if let value, !value.isEmpty {
            parts.append("= \"\(Self.oneLine(value))\"")
        }
        if enabled == false { parts.append("(off)") }
        if focused == true { parts.append("[focused]") }
        if let hiddenRows, hiddenRows > 0 { parts.append("(+\(hiddenRows) rows offscreen)") }
        return parts.joined(separator: " ")
    }

    /// Names it as what has the keyboard. Its value stays in the outline.
    public var focusSummary: String {
        let label = (name ?? "").isEmpty ? "" : " \"\(Self.oneLine(name ?? "", maxLength: 80))\""
        return (ref.isEmpty ? "" : "\(ref) ") + shortRole + label + (secure == true ? " [secure]" : "")
    }

    public var changeKey: String {
        "\(shortRole)|\(name ?? "")|\(secure == true ? "S" : value ?? "")|\(enabled ?? true)|\(focused ?? false)|\(hiddenRows ?? 0)"
    }

    public static func oneLine(_ text: String, maxLength: Int = 140) -> String {
        let cleaned =
            text
            .replacingOccurrences(of: "\r\n", with: " / ")
            .replacingOccurrences(of: "\n", with: " / ")
            .replacingOccurrences(of: "\r", with: " / ")
            .replacingOccurrences(of: "\"", with: "'")
        return cleaned.count > maxLength ? String(cleaned.prefix(maxLength - 1)) + "…" : cleaned
    }
}

/// One immutable snapshot of a window's outline and optional picture under a single `state` id.
public struct ComputerSnapshot: Codable, Sendable, Equatable {
    // MARK: - Variables

    public let stateID: String
    public let app: String
    public let bundleID: String?
    public let pid: pid_t
    public let windowID: CGWindowID
    public let title: String?
    public let bounds: ComputerBounds
    public let nodes: [ComputerNode]
    public let truncated: Bool
    public let contentHash: UInt64
    public let imageWidth: Int?
    public let imageHeight: Int?
    /// What the picture shows, in screen points: the window, or the part of it a `region` cut out.
    public let imageBounds: CGRect
    public let hasOutline: Bool
    public let createdAt: Date

    public var hasPicture: Bool { (imageWidth ?? 0) > 0 && (imageHeight ?? 0) > 0 }

    // MARK: - Initializers

    public init(
        stateID: String, app: String, bundleID: String?, pid: pid_t, windowID: CGWindowID,
        title: String?, bounds: ComputerBounds, nodes: [ComputerNode], truncated: Bool,
        imageWidth: Int? = nil, imageHeight: Int? = nil, imageBounds: CGRect? = nil, createdAt: Date = Date()
    ) {
        self.stateID = stateID
        self.app = app
        self.bundleID = bundleID
        self.pid = pid
        self.windowID = windowID
        self.title = title.map { ComputerSecrets.redactText($0) }
        self.bounds = bounds
        self.nodes = nodes
        self.truncated = truncated
        self.imageWidth = imageWidth
        self.imageHeight = imageHeight
        self.imageBounds = imageBounds ?? bounds.rect
        hasOutline = Self.hasControls(nodes, windowTitle: title)
        self.createdAt = createdAt
        contentHash = Self.hash(title: title, bounds: bounds, nodes: nodes)
    }

    // MARK: - Actions

    /// Whether `nodes` hold more than the window itself.
    public static func hasControls(_ nodes: [ComputerNode], windowTitle: String?) -> Bool {
        nodes.contains { !isChrome($0, windowTitle: windowTitle) }
    }

    private static func isChrome(_ node: ComputerNode, windowTitle: String?) -> Bool {
        if ["AXWindow", "AXGroup", "AXScrollArea", "AXSplitGroup"].contains(node.role) { return true }
        // Unnamed window control buttons (close/minimize/zoom) and the window's own title text.
        if node.role == "AXButton", (node.name ?? "").isEmpty, node.depth <= 1 { return true }
        if node.role == "AXStaticText", node.depth <= 1, let title = windowTitle, !title.isEmpty,
            node.value == title || node.name == title
        {
            return true
        }
        return false
    }

    public static func hash(title: String?, bounds: ComputerBounds, nodes: [ComputerNode]) -> UInt64 {
        var h: UInt64 = 0xcbf2_9ce4_8422_2325
        func mix(_ string: String) {
            for byte in string.utf8 {
                h ^= UInt64(byte)
                h &*= 0x1000_0000_1b3
            }
            h ^= 0xff
            h &*= 0x1000_0000_1b3
        }
        mix(title ?? "")
        mix("\(Int(bounds.x)),\(Int(bounds.y)),\(Int(bounds.width)),\(Int(bounds.height))")
        for node in nodes {
            // Omit `ref` so hashes match freshly walked trees before ref assignment.
            mix("\(node.depth)|\(node.changeKey)")
        }
        return h
    }

    /// Converts a point in this snapshot's picture pixels into screen points, refusing invalid or missing pictures.
    public func screenPoint(forPictureX x: Double, y: Double) -> Result<CGPoint, ComputerStateError> {
        guard let w = imageWidth, let h = imageHeight, w > 0, h > 0 else {
            return .failure(.noPicture(stateID))
        }
        guard x >= 0, y >= 0, x <= Double(w), y <= Double(h) else {
            return .failure(.pointOutOfBounds(x: x, y: y, width: w, height: h, stateID: stateID))
        }
        return .success(
            CGPoint(
                x: imageBounds.minX + x * imageBounds.width / Double(w),
                y: imageBounds.minY + y * imageBounds.height / Double(h)))
    }

    /// Whether a control says `text`. What the outline says of itself, such as that nothing matched, doesn't count.
    public func shows(_ text: String) -> Bool {
        nodes.contains { node in
            [node.name, node.value].contains { $0?.localizedCaseInsensitiveContains(text) == true }
        }
    }

    /// Formats the full outline (optionally projected to `query` matches + ancestors + nearby children).
    public func formatOutline(query: String? = nil) -> String {
        guard !nodes.isEmpty || query?.isEmpty == false else {
            return "No accessibility controls; use picture x/y with state \(stateID)."
        }
        let filtered = Self.matches(in: nodes, query: query).map { nodes[$0] }
        var lines: [String] = []
        if filtered.isEmpty { lines.append("Nothing matches `\(query ?? "")`.") }
        for node in filtered {
            let indent = String(repeating: "  ", count: min(node.depth, 6))
            lines.append(indent + node.outlineLine())
        }
        if truncated {
            lines.append(
                query?.isEmpty == false
                    ? "[Search stopped before the end of the window; there may be more matches.]"
                    : "[Outline truncated; pass `query` or `picture: true` for more.]")
        }
        return lines.joined(separator: "\n")
    }

    /// Formats a compact `+`/`~`/`-` diff from `previous`, or nil when full outline is shorter or clearer.
    public func formatDiff(from previous: ComputerSnapshot) -> String? {
        guard previous.windowID == windowID, previous.pid == pid else { return nil }
        let oldByRef = Dictionary(previous.nodes.map { ($0.ref, $0) }, uniquingKeysWith: { first, _ in first })
        let newByRef = Dictionary(nodes.map { ($0.ref, $0) }, uniquingKeysWith: { first, _ in first })
        var lines: [String] = []
        for node in nodes {
            if let old = oldByRef[node.ref] {
                if old.changeKey != node.changeKey { lines.append("~ " + node.outlineLine()) }
            } else {
                lines.append("+ " + node.outlineLine())
            }
        }
        let removed = previous.nodes.map(\.ref).filter { newByRef[$0] == nil }
        if !removed.isEmpty { lines.append("- " + removed.joined(separator: ", ")) }
        if lines.isEmpty { return "Nothing changed." }
        if lines.count > max(nodes.count, 10) || Double(removed.count) > Double(max(previous.nodes.count, 1)) * 0.6 {
            return nil
        }
        return lines.joined(separator: "\n")
    }

    /// Finds the one of `nodes` that looks like `old`, whose own control is gone. It has to be in the same place too:
    /// that is what a control is told apart by when it is shown, so one of its name elsewhere may be another. Nodes of an
    /// outline cut short can't show that there is only one.
    public static func refind(_ old: ComputerNode, in nodes: [ComputerNode], truncated: Bool) -> Int? {
        guard !truncated else { return nil }
        let same = nodes.indices.filter { nodes[$0].identity == old.identity }
        return same.count == 1 ? same[0] : nil
    }

    /// Where in `nodes` the matches of `query` are, with what they are in and a little of what they hold. `|` separates
    /// alternatives, and no query matches everything.
    public static func matches(in nodes: [ComputerNode], query: String?) -> [Int] {
        guard let raw = query?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return Array(nodes.indices)
        }
        let needle = raw.lowercased()
        let terms = needle.split(separator: "|").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        var keep = Set<Int>()
        for (index, node) in nodes.enumerated() {
            let text = "\(node.shortRole) \(node.name ?? "") \(node.secure == true ? "" : node.value ?? "")"
                .lowercased()
            let hit = terms.contains { text.contains($0) }
            guard hit else { continue }
            keep.insert(index)
            // Keep ancestors.
            var depth = node.depth
            var back = index - 1
            while back >= 0 && depth > 0 {
                if nodes[back].depth < depth {
                    keep.insert(back)
                    depth = nodes[back].depth
                }
                back -= 1
            }
            // Keep a few immediate descendants for context.
            for fwd in (index + 1)..<min(nodes.count, index + 8) where nodes[fwd].depth > node.depth {
                keep.insert(fwd)
            }
        }
        return keep.sorted()
    }
}

/// Errors produced when validating a `state` id, ref, or picture coordinate.
public enum ComputerStateError: Error, Sendable, Equatable, LocalizedError {
    case unknownState(String)
    case staleState(requested: String, latest: String, reason: String)
    case noPicture(String)
    case pointOutOfBounds(x: Double, y: Double, width: Int, height: Int, stateID: String)
    case refGone(ref: String, reason: String)

    public var errorDescription: String? {
        switch self {
        case .unknownState(let id): "State \(id) is unknown or expired."
        case .staleState(let req, let latest, let reason):
            req == latest
                ? "State \(req) is stale (\(reason))." : "State \(req) is stale (\(reason)); latest is \(latest)."
        case .noPicture(let id): "State \(id) has no picture; request `state` with `picture: true` before using x/y."
        case .pointOutOfBounds(let x, let y, let w, let h, let id):
            "Point (\(Self.plain(x)), \(Self.plain(y))) is outside the \(w)x\(h) picture of state \(id)."
        case .refGone(let ref, let reason): "Ref \(ref) could not be used: \(reason)."
        }
    }

    /// A number as given, which can be far outside what an integer holds.
    static func plain(_ number: Double) -> String { String(format: "%.6g", number) }
}

/// Result envelope for `computer` `state` and `act`.
public struct ComputerReply: Codable, Sendable {
    // MARK: - Variables

    public let ok: Bool
    public let effect: ComputerEffect?
    public let state: String?
    public let app: String?
    public let bundleId: String?
    public let windowId: CGWindowID?
    public let title: String?
    public let bounds: ComputerBounds?
    /// What has the app's keyboard.
    public let focused: String?
    public let outline: String?
    public let changesOnly: Bool?
    public let note: String?
    public let path: String?
    public let imageWidth: Int?
    public let imageHeight: Int?
    /// The part of the window a cropped picture shows, in window points from its top-left corner.
    public let region: ComputerBounds?
    public let mimeType: String?
    public let base64JPEG: String?
    public let handoff: Bool?
    public let opened: Bool?
    /// How many windows the action opened, when that is a burst.
    public let windowBurst: Int?

    // MARK: - Initializers

    public init(
        ok: Bool, effect: ComputerEffect? = nil, state: String? = nil, app: String? = nil,
        bundleId: String? = nil, windowId: CGWindowID? = nil, title: String? = nil,
        bounds: ComputerBounds? = nil, focused: String? = nil, outline: String? = nil, changesOnly: Bool? = nil,
        note: String? = nil, path: String? = nil, imageWidth: Int? = nil, imageHeight: Int? = nil,
        region: ComputerBounds? = nil, mimeType: String? = nil, base64JPEG: String? = nil, handoff: Bool? = nil,
        opened: Bool? = nil, windowBurst: Int? = nil
    ) {
        self.ok = ok
        self.effect = effect
        self.state = state
        self.app = app
        self.bundleId = bundleId
        self.windowId = windowId
        self.title = title.map { ComputerSecrets.redactText($0) }
        self.bounds = bounds
        self.focused = focused.map { ComputerSecrets.redactText($0) }
        self.outline = outline
        self.changesOnly = changesOnly
        self.note = note.map { ComputerSecrets.redactText($0) }
        self.path = path
        self.imageWidth = imageWidth
        self.imageHeight = imageHeight
        self.region = region
        self.mimeType = mimeType
        self.base64JPEG = base64JPEG
        self.handoff = handoff
        self.opened = opened
        self.windowBurst = windowBurst
    }
}

/// Tracks per-chat, per-window snapshots, state IDs, stable refs, and invalidation rules.
public struct ComputerStateStore: Sendable {
    // MARK: - Static Variables

    private static let maxSnapshotsPerWindow = 6

    // MARK: - Types

    private struct WindowKey: Hashable, Sendable {
        let chatID: UUID
        let pid: pid_t
        let windowID: CGWindowID
    }

    // MARK: - Variables

    private var nextStateNumber = 1
    private var nextRefNumber = 1
    private var snapshotsByID: [String: ComputerSnapshot] = [:]
    private var latestByWindow: [WindowKey: String] = [:]
    private var historyByWindow: [WindowKey: [String]] = [:]
    private var lastShownByWindow: [WindowKey: ComputerSnapshot] = [:]
    private var stableRefs: [WindowKey: [String: String]] = [:]

    // MARK: - Initializers

    public init() {}

    // MARK: - Actions

    public func snapshot(id: String) -> ComputerSnapshot? { snapshotsByID[id] }

    public func latest(chatID: UUID, pid: pid_t, windowID: CGWindowID) -> ComputerSnapshot? {
        latestByWindow[WindowKey(chatID: chatID, pid: pid, windowID: windowID)].flatMap { snapshotsByID[$0] }
    }

    public func previous(chatID: UUID, pid: pid_t, windowID: CGWindowID) -> ComputerSnapshot? {
        lastShownByWindow[WindowKey(chatID: chatID, pid: pid, windowID: windowID)]
    }

    /// The refs of controls that looked like no other in their window, by what they looked like.
    public func refs(chatID: UUID, pid: pid_t, windowID: CGWindowID) -> [String: String] {
        stableRefs[WindowKey(chatID: chatID, pid: pid, windowID: windowID)] ?? [:]
    }

    /// Assigns refs and records a new `state` id. `rawNodes` are all the window's controls and `showing` the ones a
    /// search found, so that a control is told apart from others like it whether or not they are shown.
    ///
    /// A control keeps its ref when `known` has it, by its place in `rawNodes`. Otherwise it takes the ref of one that
    /// looked the same only when neither has a double, which an outline cut short can't tell, and that ref isn't in
    /// `held`, those whose control is still there.
    public mutating func record(
        chatID: UUID, app: String, bundleID: String?, pid: pid_t, windowID: CGWindowID,
        title: String?, bounds: ComputerBounds, rawNodes: [ComputerNode], truncated: Bool,
        imageWidth: Int? = nil, imageHeight: Int? = nil, imageBounds: CGRect? = nil, markShown: Bool = true,
        showing: [Int]? = nil, known: [String?] = [], held: Set<String> = []
    ) -> ComputerSnapshot {
        let key = WindowKey(chatID: chatID, pid: pid, windowID: windowID)
        var refs = stableRefs[key] ?? [:]
        let identities = rawNodes.map(\.identity)
        let doubles = Dictionary(identities.map { ($0, 1) }, uniquingKeysWith: +).filter { $0.value > 1 }
        let taken = held.union(known.compactMap(\.self))
        var seen = Set<String>()
        var assigned: [ComputerNode] = []
        for index in showing ?? Array(rawNodes.indices) {
            let (node, identity) = (rawNodes[index], identities[index])
            let isAlone = !truncated && doubles[identity] == nil
            let ref: String
            if index < known.count, let own = known[index], !seen.contains(own) {
                ref = own
            } else if isAlone, let same = refs[identity], !taken.contains(same), !seen.contains(same) {
                ref = same
            } else {
                ref = "c\(nextRefNumber)"
                nextRefNumber += 1
            }
            refs[identity] = isAlone ? ref : nil
            seen.insert(ref)
            assigned.append(
                ComputerNode(
                    ref: ref, depth: node.depth, role: node.role, name: node.name, value: node.value,
                    enabled: node.enabled, focused: node.focused, secure: node.secure, bounds: node.bounds,
                    parentPath: node.parentPath, hiddenRows: node.hiddenRows))
        }
        // Retain refs currently visible so removed rows don't grow forever. A search shows only its matches.
        if markShown { refs = refs.filter { seen.contains($0.value) } }
        stableRefs[key] = refs

        let stateID = "s\(nextStateNumber)"
        nextStateNumber += 1
        let snap = ComputerSnapshot(
            stateID: stateID, app: app, bundleID: bundleID, pid: pid, windowID: windowID,
            title: title, bounds: bounds, nodes: assigned, truncated: truncated,
            imageWidth: imageWidth, imageHeight: imageHeight, imageBounds: imageBounds)
        snapshotsByID[stateID] = snap
        latestByWindow[key] = stateID
        if markShown { lastShownByWindow[key] = snap }
        var history = historyByWindow[key] ?? []
        history.append(stateID)
        while history.count > Self.maxSnapshotsPerWindow {
            let evicted = history.removeFirst()
            snapshotsByID.removeValue(forKey: evicted)
        }
        historyByWindow[key] = history
        return snap
    }

    /// Validates that a coordinate action's `state` is known, matches the live window size/position, and is in bounds.
    public func validatePoint(
        stateID: String, x: Double, y: Double, liveWindowID: CGWindowID, liveBounds: ComputerBounds
    ) -> Result<(snapshot: ComputerSnapshot, point: CGPoint), ComputerStateError> {
        guard let snap = snapshotsByID[stateID] else { return .failure(.unknownState(stateID)) }
        let latestSnap =
            snapshotsByID.values
            .filter { $0.pid == snap.pid && $0.windowID == snap.windowID }
            .max(by: { $0.createdAt < $1.createdAt }) ?? snap
        guard snap.windowID == liveWindowID else {
            return .failure(.staleState(requested: stateID, latest: latestSnap.stateID, reason: "window changed"))
        }
        if abs(snap.bounds.x - liveBounds.x) > 1 || abs(snap.bounds.y - liveBounds.y) > 1
            || abs(snap.bounds.width - liveBounds.width) > 1 || abs(snap.bounds.height - liveBounds.height) > 1
        {
            return .failure(
                .staleState(requested: stateID, latest: latestSnap.stateID, reason: "window moved or resized"))
        }
        return snap.screenPoint(forPictureX: x, y: y).map { (snap, $0) }
    }

    /// Invalidates all pictures/states for a window after a mutation so stale coordinates can never be reused.
    public mutating func invalidatePictures(for pid: pid_t, windowID: CGWindowID? = nil) {
        let doomed = snapshotsByID.values.filter {
            $0.pid == pid && (windowID == nil || $0.windowID == windowID) && $0.hasPicture
        }.map(\.stateID)
        for id in doomed {
            snapshotsByID.removeValue(forKey: id)
        }
    }

    public mutating func removeResources(for pid: pid_t) {
        let keys = latestByWindow.keys.filter { $0.pid == pid }
        for key in keys {
            for id in historyByWindow[key] ?? [] { snapshotsByID.removeValue(forKey: id) }
            latestByWindow.removeValue(forKey: key)
            historyByWindow.removeValue(forKey: key)
            lastShownByWindow.removeValue(forKey: key)
            stableRefs.removeValue(forKey: key)
        }
    }

    public mutating func resetDiffs(chatID: UUID) {
        for key in lastShownByWindow.keys where key.chatID == chatID {
            lastShownByWindow.removeValue(forKey: key)
        }
    }
}

/// Evaluates whether a native Mac control, key press, or menu item would pay, reusing `AgentPaymentCheck`.
public enum ComputerPaymentWeigher {
    // MARK: - Actions

    /// Checks whether clicking `controls` (target and ancestors, leaf first) pays in a window showing `shownText`.
    public static func pays(
        clicking controls: [AgentPaymentCheck.Control],
        windowTitle: String = "",
        shownText: String = "",
        hasCardFields: Bool = false
    ) -> Bool {
        let check = AgentPaymentCheck(url: "", title: windowTitle, text: shownText, hasCardFields: hasCardFields)
        if controls.isEmpty { return check.pays(action: "click", text: nil, control: nil) }
        // AX can put the only label on a child of an otherwise unnamed control.
        var actionRole: String?
        for control in controls.reversed() {
            if ["button", "menuitem", "menubutton", "link"].contains(control.role) { actionRole = control.role }
            guard !control.name.isEmpty else { continue }
            var target = control
            if let actionRole, ["statictext", "img", "heading", "group"].contains(control.role) {
                target = AgentPaymentCheck.Control(name: control.name, role: actionRole, isSubmit: control.isSubmit)
            }
            if check.pays(action: "click", text: nil, control: target) { return true }
        }
        return false
    }

    /// Checks whether pressing Return/Enter/Space (or typing a newline) pays given focused and default buttons.
    public static func paysKey(
        focused: AgentPaymentCheck.Control?,
        defaultButton: AgentPaymentCheck.Control?,
        windowTitle: String = "",
        shownText: String = "",
        hasCardFields: Bool = false
    ) -> Bool {
        let check = AgentPaymentCheck(url: "", title: windowTitle, text: shownText, hasCardFields: hasCardFields)
        return check.pays(action: "press", text: "return", control: focused)
            || (defaultButton.map { check.pays(action: "click", text: nil, control: $0) } ?? false)
    }
}
