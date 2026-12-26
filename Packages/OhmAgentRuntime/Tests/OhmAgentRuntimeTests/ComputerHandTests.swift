import CoreGraphics
import Foundation
import Testing

@testable import OhmAgentRuntime

/// An app that isn't there: it holds controls, takes or refuses each way of working them, and records what reached it.
private final class FakeScreen: ComputerScreen {
    // MARK: - Types

    struct Control {
        var role: String
        var name: String?
        var value: String?
        var isPressable = false
        var isSecure = false
        /// What inserting text does: nothing, though it says it did; or refuse.
        var insertion = Insertion.works
        var takesFocus = true
        var takesKeys = true
        var children: [Int] = []
        var parent: Int?
        /// What it offers besides a press.
        var offers: ComputerControlAction?
        var isEnabled = true
        var frame: CGRect?
    }

    enum Insertion { case works, ignored, refused }
    enum Acts { case always, delayed, inFront }

    // MARK: - Variables

    var controls: [Int: Control]
    var fuller: [Int: Control]?
    var log: [String] = []
    var isInFront = false
    var isInSight = true
    /// Whether it takes a click it is sent.
    var takesEvents = false
    /// When the app does what it was asked: at once, after a pause, or in front. Until then it only says it
    /// took it.
    var acts = Acts.always
    /// Whether it says it took a press and forgets it.
    var forgetsPresses = false
    /// How often it did something that shows, which the window's size stands for.
    var done = 0
    private var waiting: [() -> Void] = []
    var focused: Int?
    var selected: Int?
    var defaultButton: Int?
    var menuItems: Set<String> = []
    var describes = 0
    /// Keys reach the app only in front.
    var needsFront = false
    var focusesOnlyInFront = false
    var menuBar: Int?
    /// Whether a click with the pointer opens a menu or a window.
    var opens = false
    var hasOpenedSomething: Bool { opens }
    var shown: [ComputerGesture] = []

    // MARK: - Initializers

    init(_ controls: [Int: Control]) { self.controls = controls }

    // MARK: - Actions

    private func later(_ change: @escaping () -> Void) {
        waiting.append(change)
        if acts == .always || isInFront { draw() }
    }
    func draw() {
        let changes = waiting
        waiting = []
        for change in changes { change() }
    }
    private func show() { later { self.done += 1 } }

    func roots() -> [Int] { [0] }
    func read(_ element: Int) -> ComputerReading<Int>? {
        guard let control = controls[element] else { return nil }
        var reading = ComputerReading(role: control.role, name: control.name, children: control.children)
        reading.isSecure = control.isSecure
        reading.isEnabled = control.isEnabled
        reading.frame =
            control.frame ?? CGRect(x: element * 10, y: 0, width: 10 + (element == 0 ? done : 0), height: 10)
        return reading
    }
    func describeFully() -> Bool {
        describes += 1
        guard let fuller else { return false }
        controls = fuller
        return true
    }
    func press(_ element: Int) -> Bool {
        guard controls[element]?.isPressable == true else { return false }
        log.append("press \(element)")
        if !forgetsPresses { show() }
        return true
    }
    func select(_ element: Int) -> Bool {
        guard controls[element]?.role == "AXRow" else { return false }
        log.append("select \(element)")
        if selected != element { show() }
        selected = element
        return true
    }
    func isSelected(_ element: Int) -> Bool { selected == element }
    func parent(of element: Int) -> Int? { controls[element]?.parent }
    func focus(_ element: Int) -> Bool {
        guard controls[element]?.takesFocus == true, isInFront || !focusesOnlyInFront else { return false }
        focused = element
        return true
    }
    func value(of element: Int) -> String? {
        #expect(controls[element]?.isSecure != true, "A password field's value was asked for")
        return controls[element]?.value
    }
    func isSecure(_ element: Int) -> Bool { controls[element]?.isSecure == true }
    func insert(_ text: String, into element: Int) -> Bool {
        switch controls[element]?.insertion {
        case .works:
            log.append("insert \(text)")
            later {
                let held = self.controls[element]?.value ?? ""
                self.controls[element]?.value = held + text
            }
            return true
        case .ignored: return true
        case .refused, nil: return false
        }
    }
    func pressMenuItem(for stroke: ComputerStroke) -> Bool {
        guard let character = stroke.character, menuItems.contains(character) else { return false }
        log.append("menu \(character)")
        show()
        return true
    }
    func send(_ text: String) {
        log.append("keys \(text)")
        guard isInFront || !needsFront, let focused, controls[focused]?.takesKeys == true else { return }
        later { if let value = self.controls[focused]?.value { self.controls[focused]?.value = value + text } }
    }
    func send(_ stroke: ComputerStroke) {
        log.append("key \(stroke.keyCode)")
        if isInFront || !needsFront { show() }
        if stroke == .tab, let next = controls.first(where: { $0.value.isSecure })?.key { focused = next }
    }
    func postDrag(from start: CGPoint, to end: CGPoint, flags: UInt64) -> Bool {
        guard takesEvents else { return false }
        log.append("post drag")
        if !forgetsPresses { show() }
        return true
    }
    func post(_ click: ComputerClick, at point: CGPoint, on element: Int?) -> Bool {
        log.append("event \(Int(point.x / 10))")
        guard takesEvents else { return true }
        later {
            self.focused = Int(point.x / 10)
            self.done += 1
        }
        return true
    }
    func bringForward(for element: Int?) {
        log.append("front")
        isInFront = true
        draw()
    }
    func stepBack() {
        log.append("back")
        isInFront = false
    }
    func click(at point: CGPoint, _ click: ComputerClick) {
        log.append((click.isPlain ? "click" : "special click") + " \(Int(point.x / 10))")
        show()
    }
    func drag(from start: CGPoint, to end: CGPoint, flags: UInt64) {
        log.append("drag \(Int(start.x / 10)) \(Int(end.x / 10))")
        show()
    }
    func show(_ gesture: ComputerGesture, at frame: CGRect) { shown.append(gesture) }
    func perform(_ action: ComputerControlAction, on element: Int) -> Bool {
        guard controls[element]?.offers == action else { return false }
        log.append("\(action) \(element)")
        show()
        return true
    }
    func reveal(_ element: Int) -> Bool { false }
    func scroll(_ element: Int, _ direction: ComputerDirection) -> Bool {
        log.append("scroll \(element) \(direction)")
        return true
    }
    func set(_ element: Int, to value: String) -> Bool {
        controls[element]?.value = value
        return true
    }
    func selectText(_ text: String?, in element: Int) -> Bool {
        guard text == nil else { return controls[element]?.value?.contains(text!) == true }
        controls[element]?.value = ""
        return true
    }
    func selectedText(in element: Int) -> String? { nil }
    func selectedRange(in element: Int) -> NSRange? { nil }
    func element(at point: CGPoint) -> Int? { Int(point.x / 10) }
    func pause(_ seconds: Double) { if acts == .delayed { draw() } }
}

@Suite("Computer hand")
struct ComputerHandTests {
    // MARK: - Types

    private typealias Control = FakeScreen.Control

    // MARK: - Actions - Tool discovery

    @Test("Web app discovery and the compact computer summary direct agents to browser tools")
    func webAppDiscovery() async throws {
        let dispatcher = AgentToolDispatcher(artifactsDirectory: FileManager.default.temporaryDirectory)
        let result = await dispatcher.dispatch(
            AgentToolCall(name: "tool_search", argumentsJSON: #"{"query":"Discord","limit":1}"#))
        let matches = try #require(OhmJSON.parseObject(result.contentJSON)?["matches"] as? [[String: Any]])
        #expect((matches.first?["name"] as? String)?.hasPrefix("browser_") == true)

        let catalog = await dispatcher.dispatch(AgentToolCall(name: "tool_search", argumentsJSON: #"{"query":"*"}"#))
        let tools = try #require(OhmJSON.parseObject(catalog.contentJSON)?["tools"] as? [[String: String]])
        let summary = try #require(tools.first { $0["name"] == "computer" }?["summary"])
        #expect(summary.contains("browser_*"))
    }

    // MARK: - Actions - Controls

    private func hand(_ screen: FakeScreen) -> ComputerHand<FakeScreen> {
        var last = 0
        return ComputerHand(screen: screen, name: "Notes", pid: 7) {
            last += 1
            return "c\(last)"
        }
    }

    private func read(_ hand: ComputerHand<FakeScreen>) throws -> ComputerTree {
        try hand.read(window: nil, maxDepth: 12, maxNodes: 400, refsExpireInSeconds: 300)
    }

    /// A window with `field` as control 1, and enough beside it to say something.
    private func window(_ field: Control) -> FakeScreen {
        var controls = [
            0: Control(role: "AXWindow", name: "Notes", children: [1, 2, 3, 4, 5, 6]), 1: field,
            2: Control(role: "AXButton", name: "Save", isPressable: true, children: [7]),
        ]
        for index in 3...6 { controls[index] = Control(role: "AXButton", name: "Button \(index)", isPressable: true) }
        controls[7] = Control(role: "AXStaticText", value: "Save", parent: 2)
        return FakeScreen(controls)
    }

    @Test("Text and presses go through the control, and the app never comes forward")
    func quietly() throws {
        let screen = window(Control(role: "AXTextField", name: "Title", value: ""))
        let hand = hand(screen)
        #expect(try hand.type("Hello", into: 1).method == .accessibility)
        #expect(try hand.type("a\n", into: 1).method == .keys)
        // The label inside a button presses the button.
        #expect(try hand.click(7).method == .accessibility)
        #expect(screen.log == ["insert Hello", "insert a", "key 36", "press 2"])
        #expect(!screen.isInFront)
    }

    @Test("Reading and working a covered window never simulates activation or moves the pointer")
    func coveredWindow() throws {
        let screen = window(Control(role: "AXTextField", value: ""))
        screen.isInSight = false
        screen.takesEvents = true
        let hand = hand(screen)
        _ = try read(hand)
        #expect(try hand.click(2).method == .accessibility)
        #expect(try hand.click(3, ComputerClick(count: 2)).method == .events)
        #expect(try hand.type("Hi", into: 1).method == .accessibility)
        #expect(try hand.press(.tab, on: nil).method == .keys)
        screen.focused = 1
        #expect(try hand.click(1).method == .accessibility)
        #expect(screen.log == ["press 2", "event 3", "insert Hi", "key 48"])
        screen.takesEvents = false
        let refused = try hand.click(3, ComputerClick(count: 2))
        #expect(!refused.ok && refused.note != nil && !screen.log.contains("front"))
    }

    @Test("A field that ignores inserted text gets keys, and the front only when those don't arrive either")
    func fallbacks() throws {
        let screen = window(Control(role: "AXTextField", value: "", insertion: .ignored))
        #expect(try hand(screen).type("Hello", into: 1).method == .keys)
        #expect(steps(screen) == ["keys Hello"])

        let deaf = window(Control(role: "AXTextField", value: "", insertion: .refused))
        deaf.needsFront = true
        #expect(try hand(deaf).type("Hello", into: 1).method == .front)
        #expect(steps(deaf) == ["keys Hello", "front", "keys Hello", "back"])
        #expect(deaf.controls[1]?.value == "Hello")
    }

    @Test("Text is never sent twice when the app doesn't say whether it arrived")
    func uncertain() throws {
        let screen = window(Control(role: "AXUnknown", insertion: .refused))
        screen.focused = 1
        let outcome = try hand(screen).type("Hello", into: nil)
        #expect(outcome.method == .keys && !outcome.ok && outcome.note != nil)
        #expect(steps(screen) == ["keys Hello"])
    }

    private func steps(_ screen: FakeScreen) -> [String] {
        defer { screen.log = [] }
        return screen.log
    }

    @Test("A late drawing covered app receives each action once without taking the front")
    func delayed() throws {
        let screen = window(Control(role: "AXTextField", value: ""))
        (screen.acts, screen.isInSight) = (.delayed, false)
        screen.focused = 1
        let hand = hand(screen)
        #expect(try hand.click(2).method == .accessibility)
        #expect(try hand.click(3).method == .accessibility)
        _ = try read(hand)
        #expect(try hand.type("Hi\n", into: 1).ok)
        #expect(screen.controls[1]?.value == "Hi")
        #expect(screen.log == ["press 2", "press 3", "insert Hi", "key 36"])
        #expect(screen.done == 3)
    }

    @Test("Only an explicit command takes the front and a posted drag is never replayed")
    func foregroundScope() throws {
        let screen = window(Control(role: "AXTextField", value: ""))
        let hand = hand(screen)
        screen.takesEvents = true
        try hand.withFrontRequested(true) { () throws -> Void in
            #expect(try hand.click(2).method == .front)
            #expect(try hand.click(3).method == .front)
        }
        #expect(try hand.click(4).method == .accessibility)
        #expect(steps(screen) == ["front", "press 2", "press 3", "back", "press 4"])
        let end = CGPoint(x: 20, y: 5)
        #expect(try hand.drag(from: .zero, to: end, near: nil, flags: 0).method == .events)
        screen.forgetsPresses = true
        let uncertain = try hand.drag(from: .zero, to: end, near: nil, flags: 0)
        #expect(!uncertain.ok && uncertain.note != nil)
        #expect(steps(screen) == ["post drag", "post drag"])
        screen.takesEvents = false
        #expect(try hand.drag(from: .zero, to: end, near: nil, flags: 0).method == .front)
        #expect(steps(screen) == ["front", "drag 0 2", "back"])
    }

    @Test("What an app shows only in front happens once, and the front is taken once for all of it")
    func inFront() throws {
        let screen = window(Control(role: "AXTextField", value: ""))
        (screen.acts, screen.isInSight) = (.inFront, false)
        let hand = hand(screen)
        #expect(try hand.type("Hi\n", into: 1).method == .front)
        #expect(screen.controls[1]?.value == "Hi")
        #expect(steps(screen) == ["insert Hi", "front", "key 36", "back"])
        #expect(try hand.click(2).method == .front)
        #expect(steps(screen) == ["press 2", "front", "back"] && screen.done == 2)
        // What only worked in front isn't believed behind.
        screen.needsFront = true
        #expect(try hand.press(.tab, on: nil).method == .front)
    }

    @Test("Whatever kind of app it is, what it was asked happens once, and only what needs the front takes it")
    func everyKind() throws {
        for acts in [FakeScreen.Acts.always, .delayed, .inFront] {
            for (isInSight, forgets, takesEvents) in [
                (true, false, false), (false, false, false), (true, true, true), (false, true, true),
                (true, true, false), (false, true, false),
            ] where acts == .always || !isInSight {
                let screen = window(Control(role: "AXTextField", value: ""))
                (screen.acts, screen.isInSight) = (acts, isInSight)
                (screen.forgetsPresses, screen.takesEvents) = (forgets, takesEvents)
                let hand = hand(screen)
                for click in 1...3 {
                    #expect(try hand.click(2).ok)
                    #expect(screen.done == click, "\(acts) \(isInSight) \(forgets) \(takesEvents)")
                }
                #expect(try hand.type("a", into: 1).ok && hand.type("b", into: 1).ok)
                #expect(screen.controls[1]?.value == "ab")
                if acts != .inFront, !forgets { #expect(!screen.log.contains("front")) }
                #expect(!screen.isInFront)
            }
        }
    }

    @Test("An app whose actions show where it is stays there, even for what shows nothing")
    func trusted() throws {
        let screen = window(Control(role: "AXTextField", value: ""))
        let hand = hand(screen)
        #expect(try hand.click(2).method == .accessibility)
        screen.forgetsPresses = true
        let quiet = try hand.click(2)
        #expect(quiet.ok && quiet.note != nil && quiet.method == .accessibility)
        #expect(steps(screen) == ["press 2", "press 2"])
        // A row that is selected already is as it should be, and isn't clicked with anything else.
        screen.controls[4] = Control(role: "AXRow")
        for _ in 0..<2 { #expect(try self.hand(screen).click(4).note == nil) }
        #expect(steps(screen) == ["select 4", "select 4"])
    }

    @Test("A forgotten press can fall back without forcing later presses or repeating payments")
    func forgotten() throws {
        let screen = window(Control(role: "AXTextField", value: ""))
        screen.controls[3]?.name = "Pay $12"
        (screen.forgetsPresses, screen.takesEvents) = (true, true)
        let payment = try hand(screen).click(3)
        #expect(!payment.ok && payment.note != nil && screen.done == 0)
        #expect(!steps(screen).contains { $0.contains("event") || $0.contains("click") })
        let hand = hand(screen)
        #expect(try hand.click(2).method == .events)
        #expect(steps(screen) == ["press 2", "event 2"] && screen.done == 1)
        #expect(try hand.click(2).ok)
        #expect(steps(screen) == ["press 2", "event 2"])

        screen.takesEvents = false
        let other = self.hand(screen)
        #expect(try other.click(2).method == .front)
        #expect(steps(screen) == ["press 2", "event 2", "front", "click 2", "back"])
        #expect(try other.click(2).ok)
        #expect(steps(screen) == ["press 2", "event 2", "front", "click 2", "back"])

        // A covered app that never showed anything may have done it, so it is looked at before it is asked again.
        screen.isInSight = false
        #expect(try self.hand(screen).click(2).ok)
        #expect(steps(screen) == ["press 2", "front", "click 2", "back"])
    }

    @Test("When nothing works the answer says so, and a Return after text that didn't arrive isn't sent")
    func honest() throws {
        let screen = window(Control(role: "AXTextField", value: "", takesKeys: false))
        screen.controls[1]?.insertion = .refused
        let outcome = try hand(screen).type("Hi\n", into: 1)
        #expect(!outcome.ok && outcome.note != nil)
        #expect(steps(screen) == ["keys Hi", "front", "keys Hi", "back"])
    }

    @Test("Nothing is typed into a password field, named, focused or reached by a Tab in the text")
    func passwords() throws {
        let screen = window(Control(role: "AXTextField", value: ""))
        screen.controls[3] = Control(role: "AXTextField", name: "Password", isSecure: true)
        let hand = hand(screen)
        #expect(throws: BrowserBridgeError.self) { try hand.type("x", into: 3) }
        #expect(throws: BrowserBridgeError.self) { try hand.type("x", into: 3) }
        #expect(screen.log.isEmpty)
        #expect(throws: BrowserBridgeError.self) { try hand.type("me\tsecret", into: 1) }
        #expect(throws: BrowserBridgeError.self) { try hand.type("x", into: nil) }
        #expect(throws: BrowserBridgeError.self) { try hand.press(.returnKey, on: nil) }
        #expect(screen.log == ["insert me", "key 48"])
        let secret = try #require(try read(hand).nodes.first { $0.name == "Password" })
        #expect(secret.secure == true && secret.value == nil)
    }

    @Test("A shortcut presses its menu item; other keys go to the app where it is")
    func keys() throws {
        let screen = window(Control(role: "AXTextField", value: ""))
        screen.menuItems = ["s"]
        let hand = hand(screen)
        #expect(try hand.press(ComputerStroke(keyCode: 1, character: "s"), on: nil).method == .menu)
        #expect(try hand.press(ComputerStroke(keyCode: 2, character: "d"), on: nil).method == .keys)
        #expect(steps(screen) == ["menu s", "key 2"])
    }

    @Test("A page that takes no keyboard behind other apps gets it by a click, in front only when that is ignored")
    func pageKeys() throws {
        let screen = window(Control(role: "AXTextField", value: ""))
        screen.focusesOnlyInFront = true
        #expect(try hand(screen).type("Hi\n", into: 1).method == .front)
        #expect(steps(screen) == ["insert Hi", "event 1", "front", "key 36", "back"])
        (screen.focused, screen.takesEvents) = (nil, true)
        #expect(try hand(screen).type("Hi\n", into: 1).method == .keys)
        #expect(steps(screen) == ["insert Hi", "event 1", "key 36"])
    }

    @Test("A control keeps its ref from read to read, and a gone one is refused")
    func refs() throws {
        let screen = window(Control(role: "AXTextField", name: "Title", value: ""))
        let hand = hand(screen)
        let first = try read(hand)
        // A label that repeats its button isn't worth a line.
        #expect(first.nodes.count == 7)
        screen.controls[8] = Control(role: "AXButton", name: "New")
        screen.controls[0]?.children = [8, 1, 2, 3, 4, 5]
        screen.controls[6] = nil
        let second = try read(hand)
        let new = try #require(second.nodes.first { $0.name == "New" })
        #expect(!first.nodes.contains { $0.ref == new.ref })
        #expect(Set(second.nodes.map(\.ref)).subtracting([new.ref]).isSubset(of: first.nodes.map(\.ref)))
        let gone = try #require(first.nodes.first { $0.name == "Button 6" })
        #expect(throws: BrowserBridgeError.self) { try hand.element(gone.ref) }
        #expect(screen.describes == 0)
    }

    @Test("A press pays when its words say so, or when the window around a plain one is a checkout")
    func payments() throws {
        let screen = window(Control(role: "AXTextField", name: "Card", value: ""))
        let hand = hand(screen)
        #expect(!hand.weigh(clicking: 2).pays)
        screen.controls[3] = Control(role: "AXButton", name: "Pay $12", children: [8])
        screen.controls[8] = Control(role: "AXStaticText", value: "now", parent: 3)
        #expect(hand.weigh(clicking: 8).pays && hand.weigh(clicking: 8).names == ["now", "Pay $12"])

        screen.controls[4] = Control(role: "AXButton", name: "Confirm")
        screen.focused = 1
        #expect(!hand.weigh(clicking: 4).pays && !hand.weighKey().pays)
        screen.controls[5] = Control(role: "AXStaticText", value: "Order total: $12.00")
        screen.controls[6] = Control(role: "AXStaticText", value: "Payment method: Visa")
        _ = try read(hand)
        #expect(hand.weigh(clicking: 4).pays)
        #expect(hand.weigh(clicking: nil).pays)
        #expect(hand.weighKey().pays)
    }

    @Test("The right button opens a control's own menu, and the pointer's front goes back unless it opened something")
    func clicks() throws {
        let screen = window(Control(role: "AXTextField", value: ""))
        screen.controls[3]?.offers = .showMenu
        let hand = hand(screen)
        #expect(try hand.click(3, ComputerClick(isRight: true)).method == .accessibility)
        #expect(try hand.click(4, ComputerClick(count: 2)).method == .front)
        screen.opens = true
        #expect(try hand.click(4, ComputerClick(count: 2)).method == .front)
        #expect(
            steps(screen) == [
                "showMenu 3", "event 4", "front", "special click 4", "back", "event 4", "front", "special click 4",
            ])
    }

    @Test("A control goes by its name when only one has it, and a name can't stand for an old ref")
    func names() throws {
        let screen = window(Control(role: "AXTextField", name: "Title", value: ""))
        let hand = hand(screen)
        #expect(try hand.element("save") == 2)
        screen.controls[6]?.name = "Button 5"
        #expect(throws: BrowserBridgeError.self) { try hand.element("c99") }
        _ = try read(hand)
        #expect(throws: BrowserBridgeError.self) { try hand.element("Button 5") }
        #expect(throws: BrowserBridgeError.self) { try hand.element("Nowhere") }
    }

    @Test("Menus are chosen from by name, listed when a path ends at one, and an item that pays is weighed")
    func menus() throws {
        let screen = window(Control(role: "AXTextField", value: ""))
        screen.menuBar = 20
        screen.controls[20] = Control(role: "AXMenuBar", children: [21])
        screen.controls[21] = Control(role: "AXMenuBarItem", name: "File", isPressable: true, children: [22])
        screen.controls[22] = Control(role: "AXMenu", children: [23, 24, 25], parent: 21)
        screen.controls[23] = Control(role: "AXMenuItem", name: "Save As…", isPressable: true)
        screen.controls[24] = Control(
            role: "AXMenuItem", name: "Print", isPressable: true, parent: 22, isEnabled: false)
        screen.controls[25] = Control(role: "AXMenuItem", name: "Pay now", isPressable: true)
        let hand = hand(screen)
        #expect(try hand.choose(["File"]).holds == ["Save As…", "Print (off)", "Pay now"])
        #expect(screen.log.isEmpty)
        _ = try hand.choose(["file", "save as..."])
        _ = try hand.choose(["Save As"])
        #expect(throws: BrowserBridgeError.self) { try hand.choose(["File", "Print"]) }
        #expect(throws: BrowserBridgeError.self) { try hand.choose(["Edit"]) }
        // An item that is off gets one try with its menu open in front, where some come on.
        #expect(steps(screen) == ["press 23", "press 23", "front", "press 21", "key 53", "back"])
        #expect(hand.weigh(choosing: ["File", "Pay now"]).pays && !hand.weigh(choosing: ["File", "Save As"]).pays)
    }

    @Test("No new way in reaches a password field")
    func morePasswords() throws {
        let screen = window(Control(role: "AXTextField", name: "Password", isSecure: true))
        let hand = hand(screen)
        #expect(throws: BrowserBridgeError.self) { try hand.set(1, to: "x") }
        #expect(throws: BrowserBridgeError.self) { try hand.select(nil, in: 1) }
        #expect(throws: BrowserBridgeError.self) { try hand.text(of: 1) }
        screen.focused = 1
        #expect(throws: BrowserBridgeError.self) { try hand.text(of: nil) }
        #expect(screen.log.isEmpty)
    }

    @Test("A picture covers passwords and card numbers, and isn't taken of a window that is still talking")
    func secrets() throws {
        let screen = window(Control(role: "AXTextField", name: "Password", isSecure: true))
        screen.controls[0]?.frame = CGRect(x: 0, y: 0, width: 200, height: 100)
        screen.controls[3] = Control(role: "AXStaticText", value: "Visa 4242 4242 4242 4242")
        screen.controls[4] = Control(role: "AXStaticText", value: "Order 4242 4242 4242 4243")
        screen.controls[5] = Control(role: "AXTextField", name: "Security code", value: "123")
        // Out of sight, so in no picture.
        screen.controls[6] = Control(
            role: "AXTextField", isSecure: true, frame: CGRect(x: 0, y: 900, width: 10, height: 10))
        #expect(Set(try #require(screen.secretFrames(in: 0)).map { Int($0.minX / 10) }) == [1, 3, 5])
        #expect(screen.secretFrames(in: 0, limit: .zero) == nil)
        // A secret without a coverable frame fails closed.
        screen.controls[7] = Control(role: "AXTextField", isSecure: true, frame: .zero)
        #expect(screen.secretFrames(in: 0) == nil)
        // An unreadable child fails closed instead of being treated as clean.
        screen.controls.removeValue(forKey: 7)
        #expect(screen.secretFrames(in: 0) == nil)
    }

    @Test("Only an app that says almost nothing is asked for its fuller description, once")
    func thin() throws {
        let screen = FakeScreen([
            0: Control(role: "AXWindow", name: "Chat", children: [1]), 1: Control(role: "AXGroup"),
        ])
        screen.fuller = window(Control(role: "AXTextField", name: "Title", value: "")).controls
        let hand = hand(screen)
        #expect(try read(hand).nodes.count == 7)
        _ = try read(hand)
        #expect(screen.describes == 1)

        // A browser's own buttons say enough, but the page between them says nothing.
        let browser = window(Control(role: "AXGroup"))
        browser.fuller = browser.controls.merging([1: Control(role: "AXWebArea", name: "Shop", children: [9])]) { $1 }
        browser.fuller?[9] = Control(role: "AXButton", name: "Pay")
        #expect(try read(self.hand(browser)).nodes.contains { $0.name == "Pay" })
    }
}
