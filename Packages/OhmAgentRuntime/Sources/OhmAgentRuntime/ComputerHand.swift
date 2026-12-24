import CoreGraphics
import Foundation
import OhmCore

/// Reads and works one app for the `computer` tool, trying what the person notices least first: the control itself,
/// then keys sent to the app's process, and the front only when neither did it. `carryOut` decides, for every action.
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

    // MARK: - Static Variables

    /// How many times to look for a fuller description, about 0.12 seconds apart.
    private static var patience: Int { 27 }

    /// Roles that hold other controls or say everything in their name, so asking for a value is a wasted wait.
    static var valueless: Set<String> {
        [
            "AXWindow", "AXSheet", "AXGroup", "AXButton", "AXScrollArea", "AXSplitGroup", "AXToolbar", "AXTable",
            "AXOutline", "AXList", "AXRow", "AXColumn", "AXCell", "AXImage", "AXMenuBar", "AXMenuBarItem", "AXMenu",
            "AXMenuItem", "AXWebArea", "AXUnknown",
        ]
    }

    /// Parts of a window's frame that say nothing `scroll` and `set` don't do better. The buttons that close and zoom it
    /// are left out as well, as every window has them and the menus do the same.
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
    /// How the hand has the app stand now, and must for each kind of action.
    var stance = Stance.behind
    var needed: [Kind: Stance] = [:]
    /// Whether the app leaves what it says as it was until it is awake, once known.
    var drawsOnlyAwake: Bool?
    /// The least noticeable stance in which each way has worked, and the ways the app only seems to take.
    var works: [Skill: Stance] = [:]
    var isVain: Set<Skill> = []
    /// When a menu or a shortcut last did something, which may have opened a field.
    var opened: ContinuousClock.Instant?
    /// The row the last click selected.
    private var chosen: Element?
    /// How many actions deep what goes on now is.
    var depth = 0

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
        window: Element? = nil, maxDepth: Int = 40, maxNodes: Int = 800, refsExpireInSeconds: Int
    ) throws -> ComputerTree {
        refresh()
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
        guard var reading = screen.read(element), !Self.fittings.contains(reading.role), !reading.isWindowControl
        else { return }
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
            if !isMenu, reading.role != "AXWindow", reading.name != nil || value != nil {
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

    /// Clicks `element`: presses it, or what it lies in, selects its row or gives it the keyboard, and only then with the
    /// pointer, where it is by then.
    public func click(_ element: Element, _ click: ComputerClick = .init()) throws -> ComputerOutcome {
        show(.press, on: element)
        return try self.click(on: element, click) { try self.place(of: element) }
    }

    /// Clicks a place in the app, through the control there when it takes that.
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
        // Once it has come forward the pointer is surer.
        let event = Way(.events, .awake) {
            try self.stance < .front && self.screen.post(click, at: place(), on: element)
        }
        let point = Way(.front, .front) {
            try self.screen.click(at: place(), click)
            return true
        }
        guard
            let outcome = try carryOut(
                .press, on: element, [press, event, point], mayRepeat: { !pays },
                // A row that was selected before shows no change, and is as it should be.
                isSo: { self.chosen.map(self.screen.isSelected) ?? false })
        else {
            throw BrowserBridgeError.scriptError("\(name) takes no click there.")
        }
        return outcome
    }

    /// Browsers offer presses only in their fuller description.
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
            if screen.press(current) { return true }
            if screen.select(current) {
                chosen = current
                return true
            }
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
                // What comes after text that didn't arrive isn't sent, a Return least of all.
                guard next.ok else { break }
                // Return and Tab may have moved the keyboard, to a password field included.
                if case .key = piece { target = screen.focused }
            }
            return last
        }
    }

    /// Enters `part`, never twice when `target` doesn't say what it holds.
    private func enter(_ part: String, into target: Element?) throws -> ComputerOutcome {
        try refuseSecure(target)
        let before = target.flatMap { screen.value(of: $0) }
        let isField = before != nil || target.flatMap { screen.read($0)?.role }?.hasPrefix("AXText") == true
        let insert = Way(.accessibility) {
            guard let target, isField else { return false }
            _ = self.screen.focus(target)
            return self.screen.insert(part, into: target)
        }
        // A field may hold these very words, selected, as one that remembers the last ones does.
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

    /// Gives what the last menu or shortcut opened a moment to take the keyboard, as the name of a new folder does.
    private func awaitField() {
        settle()
        guard let opened, .now - opened < .seconds(2) else { return }
        for _ in 0..<16 {
            if screen.focused.flatMap({ screen.read($0)?.role })?.hasPrefix("AXText") == true { return settle() }
            screen.pause(0.05)
        }
    }

    /// Enters `part` again in a field that came up as it was typed, or that selected itself once more and lost the
    /// first letters. `field` is the one it was typed into, if any was there. One that hands the keyboard on by itself,
    /// as the boxes of a code do, is left alone.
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

    /// Presses a key where the app has the keyboard, or first gives it to `element`. A shortcut goes to the menu item
    /// it stands for.
    public func press(_ stroke: ComputerStroke, on element: Element?) throws -> ComputerOutcome {
        try inOneGo { try send(stroke, to: element) }
    }

    private func send(_ stroke: ComputerStroke, to element: Element?) throws -> ComputerOutcome {
        if element == nil, stroke.character != nil,
            let chosen = try carryOut(
                .menu, on: nil,
                [Stance.behind, .awake].map { Way(.menu, $0) { self.screen.pressMenuItem(for: stroke) } })
        {
            return chosen
        }
        if stroke == .escape, let menu = openMenu, screen.perform(.cancel, on: menu) { return outcome(.menu) }
        try refuseSecure(element)
        show(.type, on: element ?? screen.focused)
        let pays = [ComputerStroke.returnKey, .space].contains(stroke) && weighKey().pays
        // An app that isn't active takes a shortcut for a plain key, or drops it.
        let isShortcut = stroke.character != nil
        return try carryOut(
            isShortcut ? .shortcut : .key, on: element,
            keys(to: element, isShortcut ? .awake : .behind) { try self.screen.send(stroke) }, mayRepeat: { !pays })
            ?? refused("the key")
    }

    /// The ways to `send` keys to `target`: where the app is, awake, and in front, but once for each of these.
    private func keys(to target: Element?, _ first: Stance = .behind, send: @escaping () throws -> Void) -> [Way] {
        var sent: Stance?
        return [Stance.behind, .awake, .front].filter { $0 >= first }.map { stance in
            Way(stance == .front ? .front : .keys, stance) {
                let now = self.standing
                guard sent.map({ $0 < now }) ?? true else { return false }
                if let target, !self.takesKeyboard(target) {
                    guard stance > .behind else { return false }
                    let place = try self.place(of: target)
                    if stance == .front {
                        try self.screen.click(at: place, ComputerClick())
                    } else if try !self.screen.post(ComputerClick(), at: place, on: target) {
                        return false
                    }
                    self.screen.pause(0.05)
                    // Keys that would land elsewhere aren't sent.
                    guard let focused = self.screen.focused, self.isSame(focused, target) else { return false }
                }
                try self.refuseSecure(self.screen.focused)
                try send()
                sent = now
                return true
            }
        }
    }

    /// Whether `element` has the keyboard inside its app, or takes it. A web page has none while its app is behind.
    private func takesKeyboard(_ element: Element) -> Bool {
        screen.focused == element || screen.focus(element) && hasKeyboard(element)
    }

    /// Whether one is the other, or lies in it, as the text of an editor does.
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

    /// The answer when no way was open, which did nothing.
    func refused(_ what: String) -> ComputerOutcome {
        var outcome = outcome(
            .accessibility, note: "\(name) took \(what) nowhere, so nothing was sent. Name the field by `ref`.")
        outcome.ok = false
        return outcome
    }

    func outcome(_ method: ComputerOutcome.Method, note: String? = nil) -> ComputerOutcome {
        ComputerOutcome(method: stance == .front ? .front : method, note: note)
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
