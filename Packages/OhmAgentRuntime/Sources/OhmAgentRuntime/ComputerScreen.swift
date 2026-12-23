import CoreGraphics
import Foundation

/// One control as its app describes it. A password field's value is never asked for.
public struct ComputerReading<Element> {
    // MARK: - Variables

    public var role: String
    public var name: String?
    public var value: String?
    public var isEnabled = true
    public var isFocused = false
    /// A menu bar item holds items to show only while its menu is open.
    public var isOpen = false
    public var isSecure = false
    /// Part of the window's own frame, such as its close button.
    public var isWindowControl = false
    public var frame: CGRect?
    public var children: [Element] = []
    /// How many rows it holds beyond the children given, which are out of view.
    public var hiddenRows = 0

    // MARK: - Initializers

    public init(role: String, name: String? = nil, value: String? = nil, children: [Element] = []) {
        self.role = role
        self.name = name
        self.value = value
        self.children = children
    }
}

/// One key, as macOS numbers it, with its modifiers.
public struct ComputerStroke: Sendable, Equatable {
    // MARK: - Static Variables

    public static let returnKey = ComputerStroke(keyCode: 36)
    public static let tab = ComputerStroke(keyCode: 48)
    public static let space = ComputerStroke(keyCode: 49)
    public static let delete = ComputerStroke(keyCode: 51)
    public static let escape = ComputerStroke(keyCode: 53)
    /// Command-C.
    public static let copy = ComputerStroke(keyCode: 8, flags: CGEventFlags.maskCommand.rawValue, character: "c")
    /// Command-A.
    public static let selectAll = ComputerStroke(keyCode: 0, flags: CGEventFlags.maskCommand.rawValue, character: "a")

    // MARK: - Variables

    public let keyCode: UInt16
    public let flags: UInt64
    /// The character the key types without modifiers, for finding the menu item it is a shortcut for.
    public let character: String?

    // MARK: - Initializers

    public init(keyCode: UInt16, flags: UInt64 = 0, character: String? = nil) {
        self.keyCode = keyCode
        self.flags = flags
        self.character = character
    }
}

/// A click of the pointer, with either button, once or more, and with keys held.
public struct ComputerClick: Sendable, Equatable {
    // MARK: - Variables

    public var isRight = false
    public var count = 1
    /// The keys held, as macOS numbers them.
    public var flags: UInt64 = 0

    public var isPlain: Bool { self == ComputerClick() }

    // MARK: - Initializers

    public init(isRight: Bool = false, count: Int = 1, flags: UInt64 = 0) {
        self.isRight = isRight
        self.count = count
        self.flags = flags
    }
}

/// What a control may offer besides a press.
public enum ComputerControlAction: Sendable {
    /// Its shortcut menu, as a click with the right button opens.
    case showMenu
    /// What a double-click does to a file.
    case open
    /// Closes an open menu.
    case cancel
}

public enum ComputerDirection: String, Sendable {
    case up, down, left, right, top, bottom
}

/// What the agent's pointer does at a place, for the person to see.
public enum ComputerGesture: String, Sendable {
    case press, type, move
}

/// What macOS lets Ohm see and do in one app. `ComputerHand` decides what to try, and in which order; a screen only
/// carries it out, so the order is tested without a Mac app.
public protocol ComputerScreen {
    associatedtype Element: Hashable

    /// Whether the app has the keyboard now.
    var isInFront: Bool { get }
    /// Whether any of the window the app works in is in sight.
    var isInSight: Bool { get }
    /// The control the app would send keys to.
    var focused: Element? { get }
    /// The button Return presses in the window that has the keyboard.
    var defaultButton: Element? { get }

    /// The app's windows, then its menu bar.
    func roots() throws -> [Element]
    func read(_ element: Element) -> ComputerReading<Element>?
    /// Turns on the fuller description that browsers and apps built on one give only when asked. False when the app
    /// has none, which costs no wait.
    func describeFully() -> Bool

    /// Whether the app took the press. A press that opens a dialog counts, though the app answers only once it closes.
    func press(_ element: Element) -> Bool
    /// Selects the row, or opens the menu, that `element` is or lies in.
    func select(_ element: Element) -> Bool
    func isSelected(_ element: Element) -> Bool
    /// Whether `element` offered `action` and took it.
    func perform(_ action: ComputerControlAction, on element: Element) -> Bool
    /// Moves what it lies in until `element` shows.
    func reveal(_ element: Element) -> Bool
    /// Moves what the scroll area `element` shows by a page, or to an end.
    func scroll(_ element: Element, _ direction: ComputerDirection) -> Bool
    /// Gives a slider, stepper, checkbox or the like `value`, and says whether it has it then.
    func set(_ element: Element, to value: String) -> Bool
    /// Selects `text` in `element`, or everything in it.
    func selectText(_ text: String?, in element: Element) -> Bool
    func selectedText(in element: Element) -> String?
    /// Where the caret is, or what is selected.
    func selectedRange(in element: Element) -> NSRange?
    /// The app's menu bar, whose menus hold their items without being open.
    var menuBar: Element? { get }
    func parent(of element: Element) -> Element?
    func focus(_ element: Element) -> Bool
    func value(of element: Element) -> String?
    func isSecure(_ element: Element) -> Bool
    /// Puts `text` where the caret is, in place of what is selected, without a key. Whether the app took it, which may
    /// show only later.
    func insert(_ text: String, into element: Element) -> Bool
    /// Presses the menu item `stroke` is a shortcut for.
    func pressMenuItem(for stroke: ComputerStroke) -> Bool

    /// Sends to the app's process alone, in front or not, and throws when a password field could get it.
    func send(_ text: String) throws
    func send(_ stroke: ComputerStroke) throws

    /// Tells the app that it is active and its window the one with the keyboard, which makes it draw. The person's app
    /// keeps the front, and every key they press.
    func wake()
    /// Tells it that it no longer is.
    func rest()
    /// Clicks a place in the app, in the window of `element` where known, by events for its process alone. The pointer
    /// stays the person's. False when no such window is there.
    func post(_ click: ComputerClick, at point: CGPoint, on element: Element?) throws -> Bool

    /// Brings the app, and the window of `element`, to the front once the person pauses, or throws.
    func bringForward(for element: Element?) throws
    /// Gives the front back to the app that had it before `bringForward`.
    func stepBack()
    /// Whether the app shows more windows or menus than when it was brought forward.
    var hasOpenedSomething: Bool { get }
    /// Clicks with the pointer. The app must be in front and nothing may cover it there.
    func click(at point: CGPoint, _ click: ComputerClick) throws
    /// Drags with the pointer from one place in the app to another.
    func drag(from start: CGPoint, to end: CGPoint, flags: UInt64) throws
    /// Shows the person where the agent works. It moves nothing.
    func show(_ gesture: ComputerGesture, at frame: CGRect)
    func element(at point: CGPoint) -> Element?
    func pause(_ seconds: Double)
}
