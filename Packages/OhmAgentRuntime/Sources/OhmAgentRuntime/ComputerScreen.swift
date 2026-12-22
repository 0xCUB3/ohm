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

/// What macOS lets Ohm see and do in one app. `ComputerHand` decides what to try, and in which order; a screen only
/// carries it out, so the order is tested without a Mac app.
public protocol ComputerScreen {
    associatedtype Element: Hashable

    /// Whether the app has the keyboard now.
    var isInFront: Bool { get }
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
    func parent(of element: Element) -> Element?
    func focus(_ element: Element) -> Bool
    func value(of element: Element) -> String?
    func isSecure(_ element: Element) -> Bool
    /// Puts `text` where the caret is, in place of what is selected, without a key.
    func insert(_ text: String, into element: Element) -> Bool
    /// Presses the menu item `stroke` is a shortcut for.
    func pressMenuItem(for stroke: ComputerStroke) -> Bool

    /// Sends to the app's process alone, in front or not, and throws when a password field could get it.
    func send(_ text: String) throws
    func send(_ stroke: ComputerStroke) throws

    /// Brings the app, and the window of `element`, to the front, or throws.
    func bringForward(for element: Element?) throws
    /// Gives the front back to the app that had it before `bringForward`.
    func stepBack()
    /// Clicks with the pointer. The app must be in front and nothing may cover it there.
    func click(at point: CGPoint) throws
    func element(at point: CGPoint) -> Element?
    func pause(_ seconds: Double)
}
