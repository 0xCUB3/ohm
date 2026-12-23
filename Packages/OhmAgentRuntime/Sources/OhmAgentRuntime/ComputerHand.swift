import CoreGraphics
import Foundation
import OhmCore

/// Reads and works one app for the `computer` tool, trying what the person notices least first: the control itself,
/// then keys sent to the app's process, and the front only when neither did it.
///
/// It checks that text arrived before it tries another way, and never sends the same text twice when it can't tell.
public final class ComputerHand<Screen: ComputerScreen> {
    // MARK: - Types

    public typealias Element = Screen.Element

    /// A tree being read, within its limits.
    private struct Walk {
        let maxDepth: Int
        let maxNodes: Int
        let named: [[Element: String]]
        let deadline = ContinuousClock.now + .seconds(10)
        var visited = 0
        var nodes: [ComputerNode] = []
        var seen: [Element: String] = [:]
        var truncated = false
        /// Controls that say something, outside the window's own frame.
        var spoken = 0
        /// A large part of a window says nothing at all, as a page does that isn't described yet.
        var hasEmptyPage = false
        /// The size of the window being read.
        var area: CGFloat = 0

        /// Whether the app may be holding back a fuller description.
        var isThin: Bool { spoken < 5 || hasEmptyPage }
    }

    private enum Piece: Equatable {
        case text(String)
        case key(ComputerStroke)
    }

    private enum Arrival {
        case arrived, missing, unknown
    }

    // MARK: - Static Variables

    /// How many times to look for a fuller description, about 0.12 seconds apart.
    private static var patience: Int { 27 }

    /// Roles that hold other controls or say everything in their name, so asking for a value is a wasted wait.
    private static var valueless: Set<String> {
        [
            "AXWindow", "AXSheet", "AXGroup", "AXButton", "AXScrollArea", "AXSplitGroup", "AXToolbar", "AXTable",
            "AXOutline", "AXList", "AXRow", "AXColumn", "AXCell", "AXImage", "AXMenuBar", "AXMenuBarItem", "AXMenu",
            "AXMenuItem", "AXWebArea", "AXUnknown",
        ]
    }

    /// Parts of a window's frame that say nothing `scroll` and `set` don't do better.
    private static var fittings: Set<String> {
        ["AXScrollBar", "AXRuler", "AXRulerMarker", "AXSplitter", "AXGrowArea", "AXValueIndicator"]
    }

    // MARK: - Variables

    public let screen: Screen
    let name: String
    private let pid: Int32
    private let nextRef: () -> String
    private var elements: [String: Element] = [:]
    private var refs: [Element: String] = [:]
    /// What the last read showed, by name. A label comes after the controls, which it often only repeats.
    private var named: [(name: String, ref: String, isLabel: Bool, window: Int)] = []
    /// The menu open at the last read, which takes no keys while its app is behind.
    private var openMenu: Element?
    /// What the last read showed, for telling a checkout from another window.
    private var shown = ""
    /// Whether the app was asked for its fuller description, and so is not asked again.
    public private(set) var isDescribedFully = false

    // MARK: - Initializers

    /// `nextRef` gives a name no control had before, so an old ref can't come to mean another control.
    public init(screen: Screen, name: String, pid: Int32, nextRef: @escaping () -> String) {
        self.screen = screen
        self.name = name
        self.pid = pid
        self.nextRef = nextRef
    }

    // MARK: - Actions - Reading

    /// The app's controls, or those of `window`. A control keeps its ref from one read to the next. The fuller
    /// description, which costs the app work, is asked for only when the first says almost nothing.
    public func read(
        window: Element?, maxDepth: Int = 40, maxNodes: Int = 800, refsExpireInSeconds: Int
    ) throws -> ComputerTree {
        var walk = try walk(window, maxDepth: maxDepth, maxNodes: maxNodes, named: refs)
        if walk.isThin, !isDescribedFully {
            isDescribedFully = true
            if screen.describeFully() {
                let briefly = walk.nodes.count
                // Chromium begins two seconds after it is asked, and then describes a page at once.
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
        // What lies in a control of the same name is that control.
        var path: [String] = []
        var windows = 0
        named = walk.nodes.compactMap { node in
            if node.depth == 0 { windows += 1 }
            let isLabel = node.role == "AXStaticText"
            // A file in a list is a field that holds its name.
            let name =
                (isLabel ? node.value : nil) ?? node.name ?? (node.role == "AXTextField" ? node.value : nil) ?? ""
            let isRepeated = path.prefix(node.depth).contains(name)
            path = Array(path.prefix(node.depth)) + [name]
            return name.isEmpty || isRepeated || node.role == "AXWindow" ? nil : (name, node.ref, isLabel, windows)
        }
        shown = walk.nodes.lazy.compactMap { [$0.name, $0.value].compactMap(\.self).joined(separator: " ") }
            .joined(separator: "\n")
        for (element, ref) in walk.seen {
            elements[ref] = element
            refs[element] = ref
        }
        return ComputerTree(
            app: name, pid: pid, nodes: walk.nodes, truncated: walk.truncated, refsExpireInSeconds: refsExpireInSeconds)
    }

    /// Reads once. A control that has a ref in one of `named` keeps it.
    private func walk(
        _ window: Element?, maxDepth: Int, maxNodes: Int, named: [Element: String]...
    ) throws -> Walk {
        var walk = Walk(maxDepth: maxDepth, maxNodes: maxNodes, named: named)
        let roots = try window.map { [$0] } ?? screen.roots()
        guard !roots.isEmpty else {
            throw BrowserBridgeError.scriptError("\(name) offers no controls to read.")
        }
        for root in roots { visit(root, depth: 0, level: 0, inside: nil, walk: &walk) }
        return walk
    }

    /// Adds `element` and what it holds to `walk`. A group that says nothing of itself is passed through: `level`
    /// counts it, `depth` doesn't. `container` is the name of the control it lies in, which a label often repeats.
    private func visit(_ element: Element, depth: Int, level: Int, inside container: String?, walk: inout Walk) {
        guard depth < walk.maxDepth, level < 80, walk.nodes.count < walk.maxNodes, walk.visited < walk.maxNodes * 5,
            ContinuousClock.now < walk.deadline, !Task.isCancelled
        else {
            walk.truncated = true
            return
        }
        walk.visited += 1
        guard var reading = screen.read(element), !Self.fittings.contains(reading.role) else { return }
        if reading.role == "AXMenuBar" {
            // One line names the menus, which `menu` opens by those names.
            let menus = reading.children.compactMap { child in screen.read(child).map { (child, $0) } }
            reading.name = menus.compactMap(\.1.name).filter { !$0.isEmpty }.joined(separator: ", ")
            // The bar of an app's own icon has no names, and the icon is read by itself.
            if reading.name == "" { return }
            reading.children = menus.filter(\.1.isOpen).map(\.0)
        }
        let value =
            reading.isSecure || Self.valueless.contains(reading.role)
            ? nil : reading.value ?? screen.value(of: element).flatMap { $0.isEmpty ? nil : $0 }
        // A cell is what its label says, but an empty one is a place to click.
        let isSilentGroup =
            reading.name == nil
            && (["AXGroup", "AXUnknown", "AXMenuItem"].contains(reading.role)
                || reading.role == "AXCell" && !reading.children.isEmpty)
        let isEcho = reading.role == "AXStaticText" && container != nil && (value ?? reading.name) == container
        if isEcho { return }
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
            let isMenu = reading.role.hasPrefix("AXMenu")
            if !isMenu, !reading.isWindowControl, reading.role != "AXWindow", reading.name != nil || value != nil {
                walk.spoken += 1
            }
        }
        let area = reading.frame.map { $0.width * $0.height } ?? 0
        if level == 0 { walk.area = area }
        if reading.children.isEmpty, isSilentGroup ? area > 0 && area >= walk.area / 4 : reading.role == "AXWebArea" {
            walk.hasEmptyPage = true
        }
        // A closed menu holds hundreds of items nobody sees.
        if ["AXMenuBarItem", "AXMenuItem"].contains(reading.role), !reading.isOpen { return }
        for child in reading.children {
            visit(
                child, depth: isSilentGroup ? depth : depth + 1, level: level + 1,
                inside: isSilentGroup ? container : reading.name, walk: &walk)
        }
    }

    /// The control `ref` names, which must still be on screen. A name the app shows for one control alone is as good.
    public func element(_ ref: String) throws -> Element {
        if elements[ref] == nil, ref.wholeMatch(of: /c\d+/) == nil { return try element(named: ref) }
        guard let element = elements[ref] else {
            throw BrowserBridgeError.scriptError("Ref \(ref) is unknown or expired. Read the tree again for new refs.")
        }
        guard screen.read(element) != nil else {
            elements[ref] = nil
            refs[element] = nil
            throw BrowserBridgeError.scriptError("Ref \(ref) is no longer on screen. Read the tree again for new refs.")
        }
        return element
    }

    private func element(named name: String) throws -> Element {
        for isFresh in [false, true] {
            if isFresh { _ = try read(window: nil, refsExpireInSeconds: 0) }
            let same = named.filter { $0.name.caseInsensitiveCompare(name) == .orderedSame }
            // The closest there are: a control, then one in the very same letters, then in the window that leads.
            let controls = same.contains { !$0.isLabel } ? same.filter { !$0.isLabel } : same
            let exact = controls.contains { $0.name == name } ? controls.filter { $0.name == name } : controls
            let found = exact.filter { $0.window == exact.first?.window }
            if found.count == 1 { return try element(found[0].ref) }
            if found.count > 1 {
                throw BrowserBridgeError.scriptError(
                    "\(found.count) controls are named \(name): \(found.map(\.ref).joined(separator: ", ")). Use a ref."
                )
            }
        }
        throw BrowserBridgeError.scriptError(
            "\(self.name) shows no control named \(name). Read the tree for its controls.")
    }

    // MARK: - Actions - Weighing

    /// What a click on `element` presses, it and what it lies in, and whether that pays. A place with no control may
    /// be anything the window offers.
    public func weigh(clicking element: Element?) -> (names: [String], pays: Bool) {
        var controls: [AgentPaymentCheck.Control] = []
        var candidate = element
        for _ in 0..<4 {
            guard let current = candidate, let reading = screen.read(current), reading.role != "AXWindow",
                reading.role != "AXWebArea"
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

    /// What Return or Space presses: the control with the keyboard, and the window's own button for Return.
    public func weighKey() -> (names: [String], pays: Bool) {
        let check = check
        let focused = screen.focused.flatMap { element in screen.read(element).map { control($0, of: element) } }
        let standing = screen.defaultButton.flatMap { element in screen.read(element).map { control($0, of: element) } }
        let pays =
            check.pays(action: "press", text: "return", control: focused)
            || standing.map { check.pays(action: "click", text: nil, control: $0) } ?? false
        return ([standing, focused].compactMap { $0?.name }.filter { !$0.isEmpty }, pays)
    }

    private var check: AgentPaymentCheck {
        AgentPaymentCheck(url: "", title: "", text: shown, hasCardFields: false)
    }

    private func control(_ reading: ComputerReading<Element>, of element: Element) -> AgentPaymentCheck.Control {
        let isField = ["AXTextField", "AXTextArea", "AXComboBox"].contains(reading.role)
        let text = reading.name ?? (reading.isSecure || isField ? nil : reading.value ?? screen.value(of: element))
        return AgentPaymentCheck.Control(
            name: text ?? "", role: isField ? "textbox" : reading.role == "AXLink" ? "link" : "button",
            isSubmit: element == screen.defaultButton)
    }

    // MARK: - Actions - Clicking

    /// Clicks `element`: presses it, or what it lies in, selects its row or gives it the keyboard, and only then
    /// brings the app forward for the pointer.
    public func click(_ element: Element, _ click: ComputerClick = .init()) throws -> ComputerOutcome {
        show(.press, on: element)
        if act(on: element, click) { return outcome(.accessibility) }
        // Browsers offer presses only in their fuller description.
        if click.isPlain, !isDescribedFully {
            isDescribedFully = true
            if screen.describeFully() {
                for _ in 0..<Self.patience {
                    screen.pause(0.12)
                    if act(on: element, click) { return outcome(.accessibility) }
                }
            }
        }
        try screen.bringForward(for: element)
        return try clickInFront(at: place(of: element), click)
    }

    /// Clicks a place in the app, through the control there when it takes that.
    public func click(at point: CGPoint, _ click: ComputerClick = .init()) throws -> ComputerOutcome {
        screen.show(.press, at: CGRect(origin: point, size: .zero))
        let hit = screen.element(at: point)
        if let hit, act(on: hit, click) { return outcome(.accessibility) }
        try screen.bringForward(for: hit)
        return try clickInFront(at: point, click)
    }

    /// Clicks with the pointer, and gives the front back unless that would close what the click opened.
    private func clickInFront(at point: CGPoint, _ click: ComputerClick) throws -> ComputerOutcome {
        try screen.click(at: point, click)
        screen.pause(0.1)
        if !click.isRight, !screen.hasOpenedSomething { screen.stepBack() }
        return outcome(.front)
    }

    /// The middle of `element`, once it shows.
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
            // Only the pointer holds keys or clicks three times.
            guard click.flags == 0, click.isRight ? click.count == 1 : click.count == 2 else { return false }
            return offer(click.isRight ? .showMenu : .open, on: element)
        }
        var candidate: Element? = element
        // A label inside a button is not the button, but a click on it is.
        for _ in 0..<4 {
            guard let current = candidate, let role = screen.read(current)?.role, role != "AXWindow",
                role != "AXWebArea", role != "AXScrollArea"
            else { break }
            if screen.press(current) || screen.select(current) { return true }
            candidate = screen.parent(of: current)
        }
        guard let role = screen.read(element)?.role, ["AXTextField", "AXTextArea", "AXComboBox"].contains(role) else {
            return false
        }
        return screen.focus(element) && hasKeyboard(element)
    }

    /// Whether `element`, or what it lies in, took `action`.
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

    /// Types `text` into `element`, or where the app has the keyboard, in place of what is there when it `replaces`.
    public func type(
        _ text: String, into element: Element?, inFront: Bool, replaces: Bool = false
    ) throws -> ComputerOutcome {
        try refuseSecure(element)
        show(.type, on: element ?? screen.focused)
        if inFront { try screen.bringForward(for: element) }
        if let element { _ = screen.focus(element) }
        if replaces {
            _ = try select(nil, in: element)
            if text.isEmpty { return try press(.delete, on: element, inFront: inFront) }
        }
        let takesLines = (element ?? screen.focused).flatMap { screen.read($0)?.role } == "AXTextArea"
        var method: ComputerOutcome.Method = inFront ? .front : .accessibility
        var isCertain = true
        var target = element ?? screen.focused
        for piece in Self.pieces(of: text, takesLines: takesLines) {
            try Task.checkCancellation()
            try refuseSecure(target)
            switch piece {
            case .key(let stroke):
                if let target, try takeKeyboard(target) { method = .front }
                try screen.send(stroke)
                if method == .accessibility { method = .keys }
                screen.pause(0.05)
                // Return and Tab may have moved the keyboard, to a password field included.
                target = screen.focused
            case .text(let part):
                let (used, arrival) = try enter(part, into: target, method: method)
                method = used
                if arrival == .unknown { isCertain = false }
            }
        }
        if method == .front, !inFront { screen.stepBack() }
        return outcome(method, note: isCertain ? nil : Self.uncertain)
    }

    /// Enters `part`, moving on to a more noticeable way only when the last one surely did nothing.
    private func enter(
        _ part: String, into target: Element?, method: ComputerOutcome.Method
    ) throws -> (ComputerOutcome.Method, Arrival) {
        let before = target.flatMap { screen.value(of: $0) }
        if method == .front {
            try screen.send(part)
            return (.front, .arrived)
        }
        if let target, before != nil || screen.read(target)?.role.hasPrefix("AXText") == true,
            screen.insert(part, into: target)
        {
            let arrival = arrival(of: part, in: target, since: before)
            if arrival != .missing { return (method, arrival) }
        }
        if let target, before != nil, try takeKeyboard(target) {
            try screen.send(part)
            return (.front, .arrived)
        }
        try screen.send(part)
        let sent = arrival(of: part, in: target, since: before)
        if sent != .missing { return (.keys, sent) }
        try screen.bringForward(for: target)
        // It may only have been slow.
        if arrival(of: part, in: target, since: before) != .missing { return (.keys, .arrived) }
        if let target, !hasKeyboard(target) { _ = screen.focus(target) }
        try refuseSecure(screen.focused)
        try screen.send(part)
        return (.front, .arrived)
    }

    /// Whether `part` shows in `target`. A control that says nothing of what it holds leaves that unknown, and so does
    /// one that changed to something else.
    private func arrival(of part: String, in target: Element?, since before: String?) -> Arrival {
        guard let target else { return .unknown }
        for _ in 0..<30 {
            if let now = screen.value(of: target), now != before, Self.plain(now).contains(Self.plain(part)) {
                return .arrived
            }
            // One that holds nothing to read never will.
            if before == nil, screen.value(of: target) == nil { break }
            screen.pause(0.01)
        }
        let now = screen.value(of: target)
        guard now != before || (before ?? "").contains(part) else {
            return now == nil && !["AXTextField", "AXTextArea", "AXComboBox"].contains(screen.read(target)?.role ?? "")
                ? .unknown : .missing
        }
        return .unknown
    }

    /// Presses a key where the app has the keyboard, or first gives it to `element`. A shortcut goes to the menu item
    /// it stands for.
    public func press(_ stroke: ComputerStroke, on element: Element?, inFront: Bool) throws -> ComputerOutcome {
        if !inFront, element == nil, stroke.character != nil, screen.pressMenuItem(for: stroke) {
            return outcome(.menu)
        }
        if stroke == .escape, let menu = openMenu, screen.perform(.cancel, on: menu) { return outcome(.menu) }
        try refuseSecure(element)
        show(.type, on: element ?? screen.focused)
        if inFront { try screen.bringForward(for: element) }
        let cameForward = try element.map(takeKeyboard) ?? false
        try refuseSecure(screen.focused)
        try screen.send(stroke)
        if cameForward { screen.stepBack() }
        return inFront || cameForward ? outcome(.front) : outcome(.keys, note: Self.uncertain)
    }

    /// Gives `element` the keyboard inside its app. True when that took bringing the app forward, as a web page needs,
    /// which has no keyboard while its app is behind.
    private func takeKeyboard(_ element: Element) throws -> Bool {
        if screen.focused == element { return false }
        if screen.focus(element), hasKeyboard(element) { return false }
        try screen.bringForward(for: element)
        if screen.focus(element), hasKeyboard(element) { return true }
        guard let frame = screen.read(element)?.frame, !frame.isEmpty else {
            throw BrowserBridgeError.scriptError("That control has no place on screen to click.")
        }
        try screen.click(at: CGPoint(x: frame.midX, y: frame.midY), ComputerClick())
        screen.pause(0.05)
        return true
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

    private static var uncertain: String {
        "Sent without bringing the app forward, and it doesn't say whether that arrived. Only if nothing changed, repeat with `front` true."
    }

    func outcome(_ method: ComputerOutcome.Method, note: String? = nil) -> ComputerOutcome {
        ComputerOutcome(method: method, note: note)
    }

    /// `text` in the parts it is entered in. Return and Tab are keys, except in a field of several lines, where they
    /// are text.
    private static func pieces(of text: String, takesLines: Bool) -> [Piece] {
        if takesLines { return [.text(text)] }
        var pieces: [Piece] = []
        var part = ""
        for character in text {
            if character.isNewline || character == "\t" {
                if !part.isEmpty { pieces.append(.text(part)) }
                part = ""
                pieces.append(.key(character == "\t" ? .tab : .returnKey))
            } else {
                part.append(character)
            }
        }
        if !part.isEmpty { pieces.append(.text(part)) }
        return pieces
    }

    /// `text` without the differences an app makes to it on its own, such as curled quotes and hard spaces.
    private static func plain(_ text: String) -> String {
        String(
            text.compactMap { character -> Character? in
                switch character {
                case "\u{2018}", "\u{2019}": "'"
                case "\u{201C}", "\u{201D}": "\""
                case "\u{A0}": " "
                case "\r", "\r\n": "\n"
                default: character
                }
            })
    }
}
