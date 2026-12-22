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
    }

    enum Insertion { case works, ignored, refused }

    // MARK: - Variables

    var controls: [Int: Control]
    var fuller: [Int: Control]?
    var log: [String] = []
    var isInFront = false
    var focused: Int?
    var defaultButton: Int?
    var menuItems: Set<String> = []
    var describes = 0
    /// Keys reach the app only in front.
    var needsFront = false
    var focusesOnlyInFront = false

    // MARK: - Initializers

    init(_ controls: [Int: Control]) { self.controls = controls }

    // MARK: - Actions

    func roots() -> [Int] { [0] }
    func read(_ element: Int) -> ComputerReading<Int>? {
        guard let control = controls[element] else { return nil }
        var reading = ComputerReading(role: control.role, name: control.name, children: control.children)
        reading.isSecure = control.isSecure
        reading.frame = CGRect(x: element * 10, y: 0, width: 10, height: 10)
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
        return true
    }
    func select(_ element: Int) -> Bool {
        guard controls[element]?.role == "AXRow" else { return false }
        log.append("select \(element)")
        return true
    }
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
            let held = controls[element]?.value ?? ""
            controls[element]?.value = held + text
            return true
        case .ignored: return true
        case .refused, nil: return false
        }
    }
    func pressMenuItem(for stroke: ComputerStroke) -> Bool {
        guard let character = stroke.character, menuItems.contains(character) else { return false }
        log.append("menu \(character)")
        return true
    }
    func send(_ text: String) {
        log.append("keys \(text)")
        guard isInFront || !needsFront, let focused, controls[focused]?.takesKeys == true else { return }
        if let value = controls[focused]?.value { controls[focused]?.value = value + text }
    }
    func send(_ stroke: ComputerStroke) {
        log.append("key \(stroke.keyCode)")
        if stroke == .tab, let next = controls.first(where: { $0.value.isSecure })?.key { focused = next }
    }
    func bringForward(for element: Int?) {
        log.append("front")
        isInFront = true
    }
    func stepBack() {
        log.append("back")
        isInFront = false
    }
    func click(at point: CGPoint) { log.append("click \(Int(point.x / 10))") }
    func element(at point: CGPoint) -> Int? { Int(point.x / 10) }
    func pause(_ seconds: Double) {}
}

@Suite("Computer hand")
struct ComputerHandTests {
    private typealias Control = FakeScreen.Control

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
        #expect(try hand.type("Hello", into: 1, inFront: false).method == .accessibility)
        #expect(try hand.type("a\n", into: 1, inFront: false).method == .keys)
        // The label inside a button presses the button.
        #expect(try hand.click(7).method == .accessibility)
        #expect(screen.log == ["insert Hello", "insert a", "key 36", "press 2"])
        #expect(!screen.isInFront)
    }

    @Test("A field that ignores inserted text gets keys, and the front only when those don't arrive either")
    func fallbacks() throws {
        let screen = window(Control(role: "AXTextField", value: "", insertion: .ignored))
        #expect(try hand(screen).type("Hello", into: 1, inFront: false).method == .keys)
        #expect(screen.log == ["keys Hello"])

        let deaf = window(Control(role: "AXTextField", value: "", insertion: .refused))
        deaf.needsFront = true
        #expect(try hand(deaf).type("Hello", into: 1, inFront: false).method == .front)
        #expect(deaf.log == ["keys Hello", "front", "keys Hello", "back"])
        #expect(deaf.controls[1]?.value == "Hello")
    }

    @Test("Text is never sent twice when the app doesn't say whether it arrived")
    func uncertain() throws {
        let screen = window(Control(role: "AXUnknown", insertion: .refused))
        screen.focused = 1
        let outcome = try hand(screen).type("Hello", into: nil, inFront: false)
        #expect(outcome.method == .keys && outcome.note != nil)
        #expect(screen.log == ["keys Hello"])
    }

    @Test("Nothing is typed into a password field, named, focused or reached by a Tab in the text")
    func passwords() throws {
        let screen = window(Control(role: "AXTextField", value: ""))
        screen.controls[3] = Control(role: "AXTextField", name: "Password", isSecure: true)
        let hand = hand(screen)
        #expect(throws: BrowserBridgeError.self) { try hand.type("x", into: 3, inFront: false) }
        #expect(throws: BrowserBridgeError.self) { try hand.type("x", into: 3, inFront: true) }
        #expect(screen.log.isEmpty)
        #expect(throws: BrowserBridgeError.self) { try hand.type("me\tsecret", into: 1, inFront: false) }
        #expect(throws: BrowserBridgeError.self) { try hand.type("x", into: nil, inFront: false) }
        #expect(throws: BrowserBridgeError.self) { try hand.press(.returnKey, on: nil, inFront: false) }
        #expect(screen.log == ["insert me", "key 48"])
        let secret = try #require(try read(hand).nodes.first { $0.name == "Password" })
        #expect(secret.secure == true && secret.value == nil)
    }

    @Test("A shortcut presses its menu item; other keys go to the app where it is")
    func keys() throws {
        let screen = window(Control(role: "AXTextField", value: ""))
        screen.menuItems = ["s"]
        let hand = hand(screen)
        #expect(try hand.press(ComputerStroke(keyCode: 1, character: "s"), on: nil, inFront: false).method == .menu)
        #expect(try hand.press(ComputerStroke(keyCode: 2, character: "d"), on: nil, inFront: false).method == .keys)
        #expect(screen.log == ["menu s", "key 2"])
    }

    @Test("A page that has no keyboard behind other apps gets a key in front, and the front goes back")
    func pageKeys() throws {
        let screen = window(Control(role: "AXTextField", value: ""))
        screen.focusesOnlyInFront = true
        #expect(try hand(screen).type("Hi\n", into: 1, inFront: false).method == .front)
        #expect(screen.log == ["insert Hi", "front", "key 36", "back"])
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
