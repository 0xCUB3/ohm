import Foundation

/// What one chat's agent already saw of each app, so a later read tells it only what changed.
struct ComputerTreeMemory {
    // MARK: - Types

    private struct Seen {
        let bundleID: String
        let windowID: Int?
        let tree: ComputerTree
        /// Whether the agent still has it, which a new task's agent may not.
        var isKnown: Bool
    }

    private struct Report: Encodable {
        let outline: String
        /// Only given when the outline leaves out what stayed as it was.
        var changesOnly: Bool?
        var unchanged: Int?
        var truncated: Bool?
        var note: String?
    }

    /// Where a picture's pixels lie on screen.
    private struct Picture: Decodable {
        let bounds: ComputerBounds
        let pixelsPerPoint: Double
    }

    // MARK: - Static Variables

    private static let maximumTrees = 4
    /// Places worth telling, because what is in them may only be a picture.
    private static let placedRoles: Set<String> = [
        "AXWindow", "AXImage", "AXUnknown", "AXWebArea", "AXCanvas", "AXLayoutArea", "AXScrollArea",
    ]

    // MARK: - Variables

    private var seen: [Seen] = []
    /// The last picture of each app, by the name the agent calls it.
    private var pictures: [JSONValue: Picture] = [:]

    // MARK: - Actions

    /// Whether the agent has the outline of `app`, and so can be told what changed.
    func knows(_ app: ComputerApp, windowID: Int?) -> Bool { last(app, windowID)?.isKnown == true }

    /// Whether `payload` is the tree the agent already has.
    func isShown(_ payload: String, of app: ComputerApp, windowID: Int?) -> Bool {
        guard let last = last(app, windowID), let tree = Self.tree(payload) else { return false }
        return last.tree.pid == tree.pid && last.tree.nodes.map(Self.line) == tree.nodes.map(Self.line)
    }

    /// Whether a control in the tree `payload` says `text`.
    static func shows(_ text: String, in payload: String) -> Bool {
        tree(payload)?.nodes.contains { node in
            [node.name, node.value].contains { $0?.localizedCaseInsensitiveContains(text) == true }
        } == true
    }

    private func last(_ app: ComputerApp, _ windowID: Int?) -> Seen? {
        seen.first { $0.bundleID == app.bundleID && $0.windowID == windowID }
    }

    private static func tree(_ payload: String) -> ComputerTree? {
        try? JSONDecoder().decode(ComputerTree.self, from: Data(payload.utf8))
    }

    // MARK: - Actions - Pictures

    /// Keeps where the picture in `payload` lies, for places in it.
    mutating func keepPicture(_ payload: String, of arguments: [String: JSONValue]) {
        guard let app = arguments["bundleId"] ?? arguments["app"] else { return }
        pictures[app] = try? JSONDecoder().decode(Picture.self, from: Data(payload.utf8))
    }

    /// `arguments` with places in the last picture as places on screen.
    func placingOnScreen(_ arguments: [String: JSONValue]) throws -> [String: JSONValue] {
        guard arguments["inPicture"]?.boolValue == true || arguments["region"] != nil else { return arguments }
        guard let picture = (arguments["bundleId"] ?? arguments["app"]).flatMap({ pictures[$0] }) else {
            throw AgentDispatchError.invalidArguments("computer: take a `screenshot` of the app first")
        }
        var placed = arguments
        func place(_ value: Double, from origin: Int) -> Double { Double(origin) + value / picture.pixelsPerPoint }
        for (name, origin) in [
            ("x", picture.bounds.x), ("toX", picture.bounds.x), ("y", picture.bounds.y), ("toY", picture.bounds.y),
        ] {
            placed[name] = arguments[name]?.doubleValue.map { .number(place($0, from: origin)) }
        }
        if let region = arguments["region"]?.arrayValue?.compactMap(\.doubleValue), region.count == 4 {
            placed["region"] = .array(
                [
                    place(region[0], from: picture.bounds.x), place(region[1], from: picture.bounds.y),
                    region[2] / picture.pixelsPerPoint, region[3] / picture.pixelsPerPoint,
                ].map(JSONValue.number))
        }
        return placed
    }

    // MARK: - Actions - Answers

    /// The answer for a tree just read, or `payload` as it is when it holds none.
    /// `isShown` is false when the agent doesn't get this answer itself.
    mutating func answer(
        _ payload: String, of app: ComputerApp, windowID: Int?, isFull: Bool, isShown: Bool = true
    ) -> String {
        guard let tree = Self.tree(payload) else { return payload }
        let last = seen.first { $0.bundleID == app.bundleID && $0.windowID == windowID && $0.tree.pid == tree.pid }
        seen.removeAll { $0.bundleID == app.bundleID && $0.windowID == windowID }
        seen.insert(Seen(bundleID: app.bundleID, windowID: windowID, tree: tree, isKnown: isShown), at: 0)
        seen = Array(seen.prefix(Self.maximumTrees))
        let report =
            isFull || last?.isKnown != true ? nil : last.flatMap { Self.changes(from: $0.tree, to: tree) }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return (try? encoder.encode(report ?? Self.whole(tree))).map { String(decoding: $0, as: UTF8.self) } ?? payload
    }

    /// Why a picture of `app` isn't taken yet, or nil when one is needed: its controls say almost nothing.
    func reasonAgainstPicture(of app: ComputerApp) -> String? {
        guard let last = seen.first(where: { $0.bundleID == app.bundleID }) else {
            return "Read the `tree` of \(app.name) first; it usually says what a picture would."
        }
        return Self.saysLittle(last.tree)
            ? nil
            : "The `tree` of \(app.name) says what is there. When what matters is only in the picture, such as a photo or a chart, repeat with `picture` true."
    }

    /// The next task's agent may have none of it.
    mutating func beginTask() {
        for index in seen.indices { seen[index].isKnown = false }
    }

    // MARK: - Actions - Outline

    private static func whole(_ tree: ComputerTree) -> Report {
        Report(
            outline: tree.nodes.map { String(repeating: "  ", count: $0.depth) + line($0) }.joined(separator: "\n"),
            truncated: tree.truncated ? true : nil,
            note: saysLittle(tree)
                ? "Little of this app can be read. A `screenshot` shows the rest, and `inPicture` clicks a place in it."
                : nil)
    }

    /// What changed, or nil when so much did that the whole says it better.
    private static func changes(from old: ComputerTree, to new: ComputerTree) -> Report? {
        let before = Dictionary(old.nodes.map { ($0.ref, line($0)) }) { first, _ in first }
        let after = Set(new.nodes.map(\.ref))
        var lines: [String] = []
        /// The controls the one being read lies in, by depth.
        var path: [String] = []
        var changed = 0
        for node in new.nodes {
            path = Array(path.prefix(node.depth)) + [node.ref]
            let text = line(node)
            guard before[node.ref] != text else { continue }
            changed += 1
            let container = path.dropLast().last.map { " in \($0)" } ?? ""
            lines.append(before[node.ref] == nil ? "+ \(text)\(container)" : "~ \(text)")
        }
        let gone = old.nodes.map(\.ref).filter { !after.contains($0) }
        if changed + gone.count > max(12, new.nodes.count / 2) { return nil }
        if !gone.isEmpty { lines.append("- " + gone.joined(separator: " ")) }
        return Report(
            outline: lines.isEmpty ? "Nothing changed." : lines.joined(separator: "\n"),
            changesOnly: true, unchanged: new.nodes.count - changed, truncated: new.truncated ? true : nil)
    }

    /// One control in one line: its ref, what it is, what it says and how it is.
    private static func line(_ node: ComputerNode) -> String {
        var parts = [node.ref, String(node.role.dropFirst(node.role.hasPrefix("AX") ? 2 : 0)).lowercased()]
        if let name = node.name { parts.append(quoted(name)) }
        if let value = node.value, value != node.name { parts.append("= " + quoted(value)) }
        if node.secure == true { parts.append("password") }
        if node.enabled == false { parts.append("disabled") }
        if node.focused == true { parts.append("focused") }
        if placedRoles.contains(node.role), let place = node.bounds {
            parts.append("@\(place.x),\(place.y) \(place.width)x\(place.height)")
        }
        if let rows = node.hiddenRows { parts.append("(\(rows) more rows out of view)") }
        return parts.joined(separator: " ")
    }

    /// Text on one line, so what an app shows can't pass for a control of its own.
    private static func quoted(_ text: String) -> String {
        "\""
            + text.replacingOccurrences(of: "\"", with: "'").split(whereSeparator: \.isNewline).joined(separator: " / ")
            + "\""
    }

    private static func saysLittle(_ tree: ComputerTree) -> Bool {
        tree.nodes.count { node in
            node.role != "AXWindow" && !node.role.hasPrefix("AXMenu") && (node.name != nil || node.value != nil)
        } < 5
    }
}
