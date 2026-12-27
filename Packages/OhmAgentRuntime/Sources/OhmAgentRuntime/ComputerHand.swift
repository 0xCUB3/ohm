import CoreGraphics
import Foundation
import OhmCore

/// Reads and works one app for the `computer` tool, trying what the person notices least first: the control itself,
/// then keys sent to the app's process, and the front only when neither did it. `carryOut` decides, for every action.
public final class ComputerHand<Screen: ComputerScreen> {
    // MARK: - Types

    public typealias Element = Screen.Element

    private struct Walk {
        let maxDepth: Int
        let maxNodes: Int
        let named: [[Element: String]]
        let deadline = ContinuousClock.now + .seconds(10)
        var visited = 0
        var nodes: [ComputerNode] = []
        var seen: [Element: String] = [:]
        var truncated = false
        var spoken = 0
        var hasEmptyPage = false
        var area: CGFloat = 0

        var isThin: Bool { spoken < 5 || hasEmptyPage }
    }

    private enum Piece: Equatable {
        case text(String)
        case key(ComputerStroke)
    }

    // MARK: - Static Variables

    private static var patience: Int { 27 }
    static var valueless: Set<String> { ComputerRoleSets.valueless }

    // MARK: - Variables

    public let screen: Screen
    let name: String
    let allowsAutoForeground: Bool
    private let pid: Int32
    private let nextRef: () -> String
    private var elements: [String: Element] = [:]
    private var refs: [Element: String] = [:]
    private var named: [(name: String, ref: String, isLabel: Bool, window: Int)] = []
    private var openMenu: Element?
    private var shown = ""
    public private(set) var isDescribedFully = false
    var stance = Stance.behind
    var explicitFront = false
    var works: [Skill: Stance] = [:]
    var opened: ContinuousClock.Instant?
    private var chosen: Element?
    var depth = 0

    // MARK: - Initializers

    /// `nextRef` gives a name no control had before, so an old ref can't come to mean another control.
    public init(
        screen: Screen, name: String, pid: Int32, allowsAutoForeground: Bool = true, nextRef: @escaping () -> String
    ) {
        (self.screen, self.name, self.pid, self.allowsAutoForeground, self.nextRef) = (
            screen, name, pid, allowsAutoForeground, nextRef
        )
    }

    // MARK: - Actions - Reading

    /// Reads the app's controls (or `window`'s), preserving refs across reads and requesting full descriptions lazily.
    public func read(
        window: Element? = nil, maxDepth: Int = 40, maxNodes: Int = 800, refsExpireInSeconds: Int
    ) throws -> ComputerTree {
        var walk = try walk(window, maxDepth: maxDepth, maxNodes: maxNodes, named: refs)
        if walk.isThin, !isDescribedFully {
            isDescribedFully = true
            if screen.describeFully() {
                let briefly = walk.nodes.count
                for _ in 0..<Self.patience {
                    screen.pause(0.12)
                    let last = walk
                    walk = try self.walk(window, maxDepth: maxDepth, maxNodes: maxNodes, named: refs, last.seen)
                    if walk.nodes.count > briefly, walk.nodes.count == last.nodes.count { break }
                }
            }
        }
        if window == nil { (elements, refs) = ([:], [:]) }
        openMenu = walk.nodes.first { $0.role == "AXMenu" }.flatMap { node in
            walk.seen.first { $0.value == node.ref }?.key
        }
        var path: [String] = []
        var windows = 0
        named = walk.nodes.compactMap { node in
            if node.depth == 0 { windows += 1 }
            let isLabel = node.role == "AXStaticText"
            let name =
                (isLabel ? node.value : nil) ?? node.name ?? (node.role == "AXTextField" ? node.value : nil) ?? ""
            if node.depth < path.count { path.removeSubrange(node.depth...) }
            let isRepeated = path.contains(name)
            path.append(name)
            return name.isEmpty || isRepeated || node.role == "AXWindow" ? nil : (name, node.ref, isLabel, windows)
        }
        shown = ""
        for (i, node) in walk.nodes.enumerated() {
            if i > 0 { shown.append("\n") }
            shown.append(node.name ?? "")
            if node.name != nil, node.value != nil { shown.append(" ") }
            shown.append(node.value ?? "")
        }
        for (element, ref) in walk.seen { (elements[ref], refs[element]) = (element, ref) }
        return ComputerTree(
            app: name, pid: pid, nodes: walk.nodes, truncated: walk.truncated, refsExpireInSeconds: refsExpireInSeconds)
    }

    private func walk(_ window: Element?, maxDepth: Int, maxNodes: Int, named: [Element: String]...) throws -> Walk {
        var walk = Walk(maxDepth: maxDepth, maxNodes: maxNodes, named: named)
        let roots = try window.map { [$0] } ?? screen.roots()
        guard !roots.isEmpty else { throw BrowserBridgeError.scriptError("\(name) offers no controls to read.") }
        for root in roots { visit(root, depth: 0, level: 0, inside: nil, walk: &walk) }
        return walk
    }

    /// Adds `element` and descendants to `walk`; silent groups pass through without increasing `depth`.
    private func visit(_ element: Element, depth: Int, level: Int, inside container: String?, walk: inout Walk) {
        guard depth < walk.maxDepth, level < 80, walk.nodes.count < walk.maxNodes, walk.visited < walk.maxNodes * 5,
            ContinuousClock.now < walk.deadline, !Task.isCancelled
        else {
            walk.truncated = true
            return
        }
        walk.visited += 1
        guard var reading = screen.read(element), !ComputerRoleSets.fittings.contains(reading.role),
            !reading.isWindowControl
        else { return }
        if reading.role == "AXMenuBar" {
            let menus = reading.children.compactMap { child in screen.read(child).map { (child, $0) } }
            reading.name = menus.compactMap(\.1.name).filter { !$0.isEmpty }.joined(separator: ", ")
            if reading.name == "" { return }
            reading.children = menus.filter(\.1.isOpen).map(\.0)
        }
        let value =
            reading.isSecure || Self.valueless.contains(reading.role)
            ? nil : reading.value ?? screen.value(of: element).flatMap { $0.isEmpty ? nil : $0 }
        let isSilentGroup =
            reading.name == nil
            && (ComputerRoleSets.silent.contains(reading.role) || reading.role == "AXCell" && !reading.children.isEmpty)
        if reading.role == "AXStaticText", container != nil, (value ?? reading.name) == container { return }
        if !isSilentGroup {
            let ref = walk.seen[element] ?? walk.named.lazy.compactMap { $0[element] }.first ?? nextRef()
            walk.seen[element] = ref
            walk.nodes.append(
                ComputerNode(
                    ref: ref, depth: depth, role: reading.role, name: reading.name.map { String($0.prefix(200)) },
                    value: value.map { String($0.prefix(300)) }, enabled: reading.isEnabled ? nil : false,
                    focused: reading.isFocused ? true : nil, secure: reading.isSecure ? true : nil,
                    bounds: reading.frame.map(ComputerBounds.init),
                    hiddenRows: reading.hiddenRows > 0 ? reading.hiddenRows : nil))
            if !reading.role.hasPrefix("AXMenu"), reading.role != "AXWindow", reading.name != nil || value != nil {
                walk.spoken += 1
            }
        }
        let area = reading.frame.map { $0.width * $0.height } ?? 0
        if level == 0 { walk.area = area }
        if reading.children.isEmpty, isSilentGroup ? area > 0 && area >= walk.area / 4 : reading.role == "AXWebArea" {
            walk.hasEmptyPage = true
        }
        if reading.role == "AXMenuBarItem" || reading.role == "AXMenuItem", !reading.isOpen { return }
        for child in reading.children {
            visit(
                child, depth: isSilentGroup ? depth : depth + 1, level: level + 1,
                inside: isSilentGroup ? container : reading.name, walk: &walk)
        }
    }

    /// Resolves `ref` (or a unique visible control name) and checks it is still on screen.
    public func element(_ ref: String) throws -> Element {
        if elements[ref] == nil, ref.wholeMatch(of: /c\d+/) == nil { return try element(named: ref) }
        guard let element = elements[ref] else {
            throw BrowserBridgeError.scriptError("Ref \(ref) is unknown or expired. Read the tree again for new refs.")
        }
        guard screen.read(element) != nil else {
            (elements[ref], refs[element]) = (nil, nil)
            throw BrowserBridgeError.scriptError("Ref \(ref) is no longer on screen. Read the tree again for new refs.")
        }
        return element
    }

    private func element(named name: String) throws -> Element {
        for isFresh in [false, true] {
            if isFresh { _ = try read(window: nil, refsExpireInSeconds: 0) }
            let same = named.filter { $0.name.caseInsensitiveCompare(name) == .orderedSame }
            let controls = same.contains { !$0.isLabel } ? same.filter { !$0.isLabel } : same
            let exact = controls.contains { $0.name == name } ? controls.filter { $0.name == name } : controls
            let found = exact.filter { $0.window == exact.first?.window }
            if found.count == 1 { return try element(found[0].ref) }
            if found.count > 1 {
                let list = found.map(\.ref).joined(separator: ", ")
                throw BrowserBridgeError.scriptError("\(found.count) controls are named \(name): \(list). Use a ref.")
            }
        }
        throw BrowserBridgeError.scriptError(
            "\(self.name) shows no control named \(name). Read the tree for its controls.")
    }

    // MARK: - Actions - Weighing

    /// Names of `element` and its enclosing controls, and whether clicking pays.
    public func weigh(clicking element: Element?) -> (names: [String], pays: Bool) {
        var controls: [AgentPaymentCheck.Control] = []
        var candidate = element
        for _ in 0..<4 {
            guard let current = candidate, let reading = screen.read(current),
                reading.role != "AXWindow", reading.role != "AXWebArea"
            else { break }
            controls.append(control(reading, of: current))
            candidate = screen.parent(of: current)
        }
        let check = check
        let pays =
            controls.isEmpty
            ? check.pays(action: "click", text: nil, control: nil)
            : controls.contains { !$0.name.isEmpty && check.pays(action: "click", text: nil, control: $0) }
        return (controls.map(\.name).filter { !$0.isEmpty }, pays)
    }

    /// Names of the focused control and default button, and whether Return or Space pays.
    public func weighKey() -> (names: [String], pays: Bool) {
        let check = check
        let focused = screen.focused.flatMap { element in screen.read(element).map { control($0, of: element) } }
        let standing = screen.defaultButton.flatMap { element in screen.read(element).map { control($0, of: element) } }
        let pays =
            check.pays(action: "press", text: "return", control: focused)
            || standing.map { check.pays(action: "click", text: nil, control: $0) } ?? false
        return ([standing, focused].compactMap { $0?.name }.filter { !$0.isEmpty }, pays)
    }

    private var check: AgentPaymentCheck { AgentPaymentCheck(url: "", title: "", text: shown, hasCardFields: false) }

    private func control(_ reading: ComputerReading<Element>, of element: Element) -> AgentPaymentCheck.Control {
        let isField = ComputerRoleSets.text.contains(reading.role)
        let text = reading.name ?? (reading.isSecure || isField ? nil : reading.value ?? screen.value(of: element))
        return AgentPaymentCheck.Control(
            name: text ?? "", role: isField ? "textbox" : reading.role == "AXLink" ? "link" : "button",
            isSubmit: element == screen.defaultButton)
    }

    // MARK: - Actions - Clicking

    /// Clicks `element`, preferring accessibility actions and events before moving the pointer.
    public func click(_ element: Element, _ click: ComputerClick = .init()) throws -> ComputerOutcome {
        show(.press, on: element)
        return try self.click(on: element, click) { try self.place(of: element) }
    }

    public func click(at point: CGPoint, _ click: ComputerClick = .init()) throws -> ComputerOutcome {
        screen.show(.press, at: CGRect(origin: point, size: .zero))
        return try self.click(on: screen.element(at: point), click) { point }
    }

    private func click(
        on element: Element?, _ click: ComputerClick, at place: @escaping () throws -> CGPoint
    ) throws -> ComputerOutcome {
        let pays = weigh(clicking: element).pays
        chosen = nil
        let press = Way(.accessibility) {
            element.map { self.act(on: $0, click) || self.actDescribed($0, click) } ?? false
        }
        let event = Way(.events) {
            try self.stance < .front && self.screen.post(click, at: place(), on: element)
        }
        let point = Way(.front, .front) {
            try self.screen.click(at: place(), click)
            return true
        }
        guard
            let outcome = try carryOut(
                .press, on: element, [press, event, point], mayRepeat: { !pays },
                isSo: {
                    if let chosen = self.chosen { return self.screen.isSelected(chosen) }
                    guard click.isPlain, let element, self.screen.focused == element,
                        let role = self.screen.read(element)?.role
                    else { return false }
                    return ComputerRoleSets.text.contains(role)
                })
        else { throw BrowserBridgeError.scriptError("\(name) takes no click there.") }
        return outcome
    }

    private func actDescribed(_ element: Element, _ click: ComputerClick) -> Bool {
        guard click.isPlain, !isDescribedFully else { return false }
        isDescribedFully = true
        guard screen.describeFully() else { return false }
        for _ in 0..<Self.patience {
            screen.pause(0.12)
            if act(on: element, click) { return true }
        }
        return false
    }

    public func place(of element: Element) throws -> CGPoint {
        guard let frame = screen.read(element)?.frame, !frame.isEmpty else {
            throw BrowserBridgeError.scriptError("That control has no place on screen to click.")
        }
        return CGPoint(x: frame.midX, y: frame.midY)
    }

    func show(_ gesture: ComputerGesture, on element: Element?) {
        if let frame = element.flatMap({ screen.read($0)?.frame }), !frame.isEmpty { screen.show(gesture, at: frame) }
    }

    private func act(on element: Element, _ click: ComputerClick) -> Bool {
        guard click.isPlain else {
            guard click.flags == 0, click.isRight ? click.count == 1 : click.count == 2 else { return false }
            return offer(click.isRight ? .showMenu : .open, on: element)
        }
        var candidate: Element? = element
        for _ in 0..<4 {
            guard let current = candidate, let role = screen.read(current)?.role,
                role != "AXWindow", role != "AXWebArea", role != "AXScrollArea"
            else { break }
            if screen.press(current) { return true }
            if screen.select(current) {
                chosen = current
                return true
            }
            candidate = screen.parent(of: current)
        }
        guard let role = screen.read(element)?.role, ComputerRoleSets.text.contains(role) else { return false }
        return screen.focus(element) && hasKeyboard(element)
    }

    private func offer(_ action: ComputerControlAction, on element: Element) -> Bool {
        var candidate: Element? = element
        for _ in 0..<4 {
            guard let current = candidate, screen.read(current)?.role != "AXWindow" else { break }
            if screen.perform(action, on: current) { return true }
            candidate = screen.parent(of: current)
        }
        return false
    }

    // MARK: - Actions - Typing

    /// Types `text` into `element` (or the focused control), replacing existing contents when `replaces` is true.
    public func type(_ text: String, into element: Element?, replaces: Bool = false) throws -> ComputerOutcome {
        if element == nil { awaitField() }
        try refuseSecure(element)
        show(.type, on: element ?? screen.focused)
        return try inOneGo {
            if replaces {
                let selected = try select(nil, in: element)
                if text.isEmpty { return try press(.delete, on: element) }
                guard selected.ok else { return selected }
            }
            var target = element ?? screen.focused
            let takesLines = target.flatMap { screen.read($0)?.role } == "AXTextArea"
            var last = outcome(.accessibility)
            for piece in Self.pieces(of: text, takesLines: takesLines) {
                try Task.checkCancellation()
                let next =
                    switch piece {
                    case .key(let stroke): try press(stroke, on: target)
                    case .text(let part): try enter(part, into: target)
                    }
                last = ComputerOutcome(method: max(last.method, next.method), note: next.note)
                last.ok = next.ok
                guard next.ok else { break }
                if case .key = piece { target = screen.focused }
            }
            return last
        }
    }

    private func enter(_ part: String, into target: Element?) throws -> ComputerOutcome {
        try refuseSecure(target)
        let before = target.flatMap { screen.value(of: $0) }
        let isField = before != nil || target.flatMap { screen.read($0)?.role }?.hasPrefix("AXText") == true
        let insert = Way(.accessibility) {
            guard let target, isField else { return false }
            return self.screen.insert(part, into: target)
        }
        let same = before.map { before in
            guard let range = target.flatMap({ self.screen.selectedRange(in: $0) }), range.length > 0,
                NSMaxRange(range) <= (before as NSString).length
            else { return false }
            return (before as NSString).replacingCharacters(in: range, with: part) == before
        }
        let shows = before.map { before in { same == true || target.flatMap { self.screen.value(of: $0) } != before } }
        let entered = try carryOut(
            .text, on: target, [insert] + keys(to: target) { try self.screen.send(part) },
            mayRepeat: { before.map { !Self.plain($0).contains(Self.plain(part)) } ?? false }, shows: shows)
        if entered?.ok == true, entered?.method != .accessibility { try mend(part, typedInto: isField ? target : nil) }
        return entered ?? refused("the text")
    }

    private func awaitField() {
        settle()
        guard let opened, .now - opened < .seconds(2) else { return }
        for _ in 0..<16 {
            if screen.focused.flatMap({ screen.read($0)?.role })?.hasPrefix("AXText") == true { return settle() }
            screen.pause(0.05)
        }
    }

    private func mend(_ part: String, typedInto field: Element?) throws {
        settle()
        guard let now = screen.focused, !screen.isSecure(now),
            screen.read(now)?.role.hasPrefix("AXText") == true, let held = screen.value(of: now)
        else { return }
        let lostFirst = part.hasSuffix(held) && (1...2).contains(part.count - held.count)
        guard lostFirst || field == nil && !Self.plain(held).contains(Self.plain(part)) else { return }
        guard screen.selectText(nil, in: now) else { return }
        try screen.send(part)
        settle()
    }

    /// Presses `stroke` at the focused control or `element`, routing shortcuts through matching menu items first.
    public func press(_ stroke: ComputerStroke, on element: Element?) throws -> ComputerOutcome {
        try inOneGo { try send(stroke, to: element) }
    }

    private func send(_ stroke: ComputerStroke, to element: Element?) throws -> ComputerOutcome {
        if element == nil, stroke.character != nil,
            let chosen = try carryOut(
                .menu, on: nil,
                [Way(.menu) { self.screen.pressMenuItem(for: stroke) }])
        {
            return chosen
        }
        if stroke == .escape, let menu = openMenu, screen.perform(.cancel, on: menu) { return outcome(.menu) }
        try refuseSecure(element)
        show(.type, on: element ?? screen.focused)
        let pays = (stroke == .returnKey || stroke == .space) && weighKey().pays
        let isShortcut = stroke.character != nil
        return try carryOut(
            isShortcut ? .shortcut : .key, on: element,
            keys(to: element) { try self.screen.send(stroke) }, mayRepeat: { !pays })
            ?? refused("the key")
    }

    private func keys(to target: Element?, send: @escaping () throws -> Void) -> [Way] {
        var sent: Stance?
        return [Stance.behind, .front].map { stance in
            Way(stance == .front ? .front : .keys, stance) {
                let now = self.standing
                guard sent.map({ $0 < now }) ?? true else { return false }
                if let target, !self.takesKeyboard(target) {
                    let place = try self.place(of: target)
                    if stance == .front {
                        try self.screen.click(at: place, ComputerClick())
                    } else if try !self.screen.post(ComputerClick(), at: place, on: target) {
                        return false
                    }
                    self.screen.pause(0.05)
                    guard let focused = self.screen.focused, self.isSame(focused, target) else { return false }
                }
                try self.refuseSecure(self.screen.focused)
                try send()
                sent = now
                return true
            }
        }
    }

    private func takesKeyboard(_ element: Element) -> Bool {
        screen.focused == element || screen.focus(element) && hasKeyboard(element)
    }

    private func isSame(_ one: Element, _ other: Element) -> Bool {
        func lies(_ inner: Element, in outer: Element) -> Bool {
            sequence(first: inner, next: screen.parent).prefix(6).contains(outer)
        }
        return lies(one, in: other) || lies(other, in: one) && screen.read(one)?.role != "AXWindow"
    }

    private func hasKeyboard(_ element: Element) -> Bool {
        for _ in 0..<5 {
            guard let focused = screen.focused else { return false }
            if focused == element { return true }
            screen.pause(0.01)
        }
        return false
    }

    func refuseSecure(_ element: Element?) throws {
        guard let element, screen.isSecure(element) else { return }
        throw BrowserBridgeError.unsupportedAction(
            "A password field has the keyboard. Computer use never types there; ask the user to.")
    }

    // MARK: - Actions - Answers

    func refused(_ what: String) -> ComputerOutcome {
        var outcome = outcome(
            .accessibility, note: "\(name) took \(what) nowhere, so nothing was sent. Name the field by `ref`.")
        outcome.ok = false
        return outcome
    }

    func outcome(_ method: ComputerOutcome.Method, note: String? = nil) -> ComputerOutcome {
        ComputerOutcome(method: stance == .front ? .front : method, note: note)
    }

    private static func pieces(of text: String, takesLines: Bool) -> [Piece] {
        if takesLines { return [.text(text)] }
        var pieces: [Piece] = []
        var part = ""
        for character in text {
            if character.isNewline || character == "\t" {
                if !part.isEmpty {
                    pieces.append(.text(part))
                    part = ""
                }
                pieces.append(.key(character == "\t" ? .tab : .returnKey))
            } else {
                part.append(character)
            }
        }
        if !part.isEmpty { pieces.append(.text(part)) }
        return pieces
    }

    private static func plain(_ text: String) -> String {
        var out = ""
        out.reserveCapacity(text.utf8.count)
        for character in text {
            switch character {
            case "\u{2018}", "\u{2019}": out.append("'")
            case "\u{201C}", "\u{201D}": out.append("\"")
            case "\u{A0}": out.append(" ")
            case "\r", "\r\n": out.append("\n")
            default: out.append(character)
            }
        }
        return out
    }
}

/// Non-generic backing storage so generic `ComputerHand` reuses role sets without per-node allocations.
private enum ComputerRoleSets {
    static let valueless: Set<String> = [
        "AXWindow", "AXSheet", "AXGroup", "AXButton", "AXScrollArea", "AXSplitGroup", "AXToolbar", "AXTable",
        "AXOutline", "AXList", "AXRow", "AXColumn", "AXCell", "AXImage", "AXMenuBar", "AXMenuBarItem", "AXMenu",
        "AXMenuItem", "AXWebArea", "AXUnknown",
    ]
    static let fittings: Set<String> = [
        "AXScrollBar", "AXRuler", "AXRulerMarker", "AXSplitter", "AXGrowArea", "AXValueIndicator",
    ]
    static let silent: Set<String> = ["AXGroup", "AXUnknown", "AXMenuItem"]
    static let text: Set<String> = ["AXTextField", "AXTextArea", "AXComboBox"]
}
