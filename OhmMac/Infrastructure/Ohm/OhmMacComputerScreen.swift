import AppKit
import ApplicationServices
import Carbon.HIToolbox
import OhmAgentRuntime
import Synchronization

/// One running app as `ComputerHand` sees and works it, through Accessibility and Core Graphics.
struct OhmMacComputerScreen: ComputerScreen {
    // MARK: - Types

    struct Element: Hashable {
        let native: AXUIElement

        static func == (one: Self, other: Self) -> Bool { CFEqual(one.native, other.native) }
        func hash(into hasher: inout Hasher) { hasher.combine(CFHash(native)) }
    }

    /// The app that had the front before this one was brought there.
    private final class Earlier { var app: NSRunningApplication? }

    // MARK: - Static Variables

    /// The apps describing themselves fully because Ohm asked.
    private static let describing = Mutex<Set<pid_t>>([])

    private static let secureField = "AXSecureTextField"
    private static let windowControls: Set<String> = [
        kAXCloseButtonSubrole, kAXMinimizeButtonSubrole, kAXZoomButtonSubrole, kAXFullScreenButtonSubrole,
    ]
    /// What `read` asks for in one trip to the app, in this order. A value isn't among them, because a password
    /// field's is never asked for.
    private static let readAttributes = [
        kAXRoleAttribute, kAXSubroleAttribute, kAXTitleAttribute, kAXDescriptionAttribute, kAXEnabledAttribute,
        kAXFocusedAttribute, kAXSelectedAttribute, kAXPositionAttribute, kAXSizeAttribute, kAXChildrenAttribute,
    ]
    private static let menuAttributes = [
        kAXMenuItemCmdCharAttribute, kAXMenuItemCmdModifiersAttribute, kAXEnabledAttribute, kAXChildrenAttribute,
    ]

    // MARK: - Variables

    let app: NSRunningApplication
    private let root: AXUIElement
    private let earlier = Earlier()

    private var name: String { app.localizedName ?? "The app" }

    var isInFront: Bool {
        NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier
    }

    var focused: Element? { Self.element(root, kAXFocusedUIElementAttribute) }

    var defaultButton: Element? {
        (Self.element(root, kAXFocusedWindowAttribute) ?? Self.element(root, kAXMainWindowAttribute)).flatMap {
            Self.element($0.native, kAXDefaultButtonAttribute)
        }
    }

    // MARK: - Initializers

    init(_ app: NSRunningApplication) {
        self.app = app
        root = AXUIElementCreateApplication(app.processIdentifier)
    }

    // MARK: - Actions - Reading

    func roots() -> [Element] {
        let children = Self.elements(root, kAXChildrenAttribute)
        let isMenuBar = children.map { Self.string($0.native, kAXRoleAttribute) == kAXMenuBarRole }
        return zip(children, isMenuBar).filter { !$1 }.map(\.0) + zip(children, isMenuBar).filter { $1 }.map(\.0)
    }

    /// The app's window that fills `bounds`. Accessibility gives no window IDs, so it is the one with the same frame,
    /// and title where known.
    func window(filling bounds: CGRect, title: String?) -> Element? {
        let sameFrame = Self.elements(root, kAXWindowsAttribute).filter { window in
            guard let frame = Self.frame(window.native) else { return false }
            return abs(frame.minX - bounds.minX) < 2 && abs(frame.minY - bounds.minY) < 2
                && abs(frame.width - bounds.width) < 2 && abs(frame.height - bounds.height) < 2
        }
        return sameFrame.first { Self.string($0.native, kAXTitleAttribute) == title } ?? sameFrame.first
    }

    func read(_ element: Element) -> ComputerReading<Element>? {
        guard let values = Self.values(element.native, Self.readAttributes), let role = values[0] as? String else {
            return nil
        }
        let subrole = values[1] as? String
        // A window's close button says only by its subrole what it is.
        let name = [values[2], values[3], role == kAXButtonRole ? values[1] : nil].lazy.compactMap { $0 as? String }
            .first { !$0.isEmpty }
        var reading = ComputerReading(role: role, name: name, children: Self.asElements(values[9]))
        reading.isEnabled = values[4] as? Bool != false
        reading.isFocused = values[5] as? Bool == true
        reading.isOpen = values[6] as? Bool == true
        reading.isSecure = role == Self.secureField || subrole == Self.secureField
        reading.isWindowControl = subrole.map(Self.windowControls.contains) ?? false
        reading.frame = Self.frame(position: values[7], size: values[8])
        return reading
    }

    /// A value as a person reads it: text, or a number such as a checkbox's.
    func value(of element: Element) -> String? {
        let value = Self.attribute(element.native, kAXValueAttribute)
        return value as? String ?? (value as? NSNumber)?.stringValue
    }

    func describeFully() -> Bool {
        guard isBuiltOnChromium else { return false }
        _ = Self.describing.withLock { $0.insert(app.processIdentifier) }
        // Electron answers to the first name, other apps built on Chromium to the second, which say they refuse it
        // and turn it on all the same.
        if AXUIElementSetAttributeValue(root, "AXManualAccessibility" as CFString, kCFBooleanTrue) == .success {
            return true
        }
        return AXUIElementSetAttributeValue(root, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
            != .attributeUnsupported
    }

    /// Whether the app carries Chromium, itself or in Electron, whose framework is named after the app.
    private var isBuiltOnChromium: Bool {
        let folder = app.bundleURL?.appending(path: "Contents/Frameworks").path ?? ""
        return (try? FileManager.default.contentsOfDirectory(atPath: folder))?
            .contains { $0.hasSuffix(" Framework.framework") } == true
    }

    /// Ends the app's extra work for `describeFully`.
    func describeBriefly() { Self.describeBriefly(app.processIdentifier) }

    /// Ends it in every app at once, as Ohm quits and can't come back to it. It doesn't wait for an action under way.
    static func describeBriefly() { describing.withLock { $0 }.forEach(describeBriefly) }

    private static func describeBriefly(_ pid: pid_t) {
        guard describing.withLock({ $0.remove(pid) }) != nil else { return }
        let root = AXUIElementCreateApplication(pid)
        // An app that hangs doesn't hold up a quit.
        AXUIElementSetMessagingTimeout(root, 0.3)
        for name in ["AXManualAccessibility", "AXEnhancedUserInterface"] {
            AXUIElementSetAttributeValue(root, name as CFString, kCFBooleanFalse)
        }
    }

    // MARK: - Actions - Controls

    func press(_ element: Element) -> Bool {
        guard let action = [kAXPressAction, kAXPickAction].first(where: Self.actions(of: element.native).contains)
        else { return false }
        let result = AXUIElementPerformAction(element.native, action as CFString)
        // Out of time means a dialog is open: clicking as well would press twice.
        return result == .success || result == .cannotComplete
    }

    func select(_ element: Element) -> Bool {
        guard Self.string(element.native, kAXRoleAttribute) == kAXRowRole,
            Self.isSettable(element.native, kAXSelectedAttribute)
        else { return false }
        return Self.set(element.native, kAXSelectedAttribute, kCFBooleanTrue)
    }

    func parent(of element: Element) -> Element? { Self.element(element.native, kAXParentAttribute) }

    func focus(_ element: Element) -> Bool { Self.set(element.native, kAXFocusedAttribute, kCFBooleanTrue) }

    func isSecure(_ element: Element) -> Bool {
        [kAXSubroleAttribute, kAXRoleAttribute].contains { Self.string(element.native, $0) == Self.secureField }
    }

    func insert(_ text: String, into element: Element) -> Bool {
        guard !IsSecureEventInputEnabled() else { return false }
        // A web page says it took text at the caret when it didn't, and takes a whole value. Apps mostly take text at
        // the caret, and only then notice it as typing.
        return Self.isInPage(element.native)
            ? replaceValue(of: element, with: text) || insertAtCaret(text, in: element)
            : insertAtCaret(text, in: element) || replaceValue(of: element, with: text)
    }

    private func insertAtCaret(_ text: String, in element: Element) -> Bool {
        let before = value(of: element)
        guard Self.isSettable(element.native, kAXSelectedTextAttribute),
            Self.set(element.native, kAXSelectedTextAttribute, text as CFString)
        else { return false }
        for _ in 0..<10 {
            if value(of: element) != before { return true }
            pause(0.01)
        }
        return false
    }

    /// Gives the field a whole value: what it holds, with `text` where the caret is.
    private func replaceValue(of element: Element, with text: String) -> Bool {
        guard let before = value(of: element) as NSString?, Self.isSettable(element.native, kAXValueAttribute) else {
            return false
        }
        var range = CFRange(location: before.length, length: 0)
        if let selected = Self.attribute(element.native, kAXSelectedTextRangeAttribute),
            CFGetTypeID(selected) == AXValueGetTypeID()
        {
            AXValueGetValue(selected as! AXValue, .cfRange, &range)
        } else if before.length > 0 {
            return false
        }
        guard range.location >= 0, range.length >= 0, range.location + range.length <= before.length else {
            return false
        }
        let whole = before.replacingCharacters(
            in: NSRange(location: range.location, length: range.length), with: text)
        return Self.set(element.native, kAXValueAttribute, whole as CFString)
    }

    func pressMenuItem(for stroke: ComputerStroke) -> Bool {
        let flags = CGEventFlags(rawValue: stroke.flags)
        guard flags.contains(.maskCommand), let character = stroke.character,
            let bar = Self.element(root, kAXMenuBarAttribute)
        else { return false }
        // The menu's own numbering: Command is always meant, and these come with it.
        let wanted =
            (flags.contains(.maskShift) ? 1 : 0) + (flags.contains(.maskAlternate) ? 2 : 0)
            + (flags.contains(.maskControl) ? 4 : 0)
        var menus = Self.elements(bar.native, kAXChildrenAttribute)
        var visited = 0
        while let next = menus.popLast(), visited < 1_500 {
            visited += 1
            guard let values = Self.values(next.native, Self.menuAttributes) else { continue }
            if (values[0] as? String)?.caseInsensitiveCompare(character) == .orderedSame,
                values[1] as? Int ?? 0 == wanted
            {
                return values[2] as? Bool == true && press(next)
            }
            menus += Self.asElements(values[3])
        }
        return false
    }

    // MARK: - Actions - Keyboard

    func send(_ text: String) throws {
        var chunk: [UInt16] = []
        for character in text {
            // An event carries at most 20 UTF-16 units.
            if chunk.count + character.utf16.count > 20 {
                try post(ComputerStroke(keyCode: 0), text: chunk)
                chunk.removeAll()
            }
            chunk.append(contentsOf: character.utf16)
        }
        if !chunk.isEmpty { try post(ComputerStroke(keyCode: 0), text: chunk) }
    }

    func send(_ stroke: ComputerStroke) throws { try post(stroke, text: []) }

    /// Sends one key, or `text` in its place, to the app's process alone, once it is sure no password field has the
    /// keyboard.
    private func post(_ stroke: ComputerStroke, text: [UInt16]) throws {
        try Task.checkCancellation()
        guard !IsSecureEventInputEnabled(), focused.map(isSecure) != true else {
            throw BrowserBridgeError.unsupportedAction(
                "A password field has the keyboard. Computer use never types there; ask the user to.")
        }
        let source = CGEventSource(stateID: .privateState)
        for isDown in [true, false] {
            guard let event = CGEvent(keyboardEventSource: source, virtualKey: stroke.keyCode, keyDown: isDown) else {
                throw BrowserBridgeError.scriptError("macOS refused the key.")
            }
            // Arrow and function keys arrive with flags of their own, which stay.
            event.flags = event.flags.intersection([.maskNumericPad, .maskSecondaryFn])
                .union(CGEventFlags(rawValue: stroke.flags))
            if !text.isEmpty { event.keyboardSetUnicodeString(stringLength: text.count, unicodeString: text) }
            event.postToPid(app.processIdentifier)
        }
        pause(0.01)
    }

    // MARK: - Actions - Coming Forward

    /// Makes `window` the one keys go to, without bringing the app forward.
    func makeMain(_ window: Element) { _ = Self.set(window.native, kAXMainAttribute, kCFBooleanTrue) }

    /// Brings the app to the front and waits until macOS says it is there.
    func bringForward(for element: Element?) throws {
        if let element, let window = Self.element(element.native, kAXWindowAttribute) ?? Self.asWindow(element) {
            AXUIElementPerformAction(window.native, kAXRaiseAction as CFString)
        }
        if !isInFront {
            earlier.app = NSWorkspace.shared.frontmostApplication
            Self.activate(app)
        }
        for _ in 0..<75 where !isInFront { pause(0.02) }
        guard isInFront else {
            throw BrowserBridgeError.scriptError("\(name) did not come to the front, so nothing was sent.")
        }
    }

    func stepBack() {
        guard isInFront, let app = earlier.app, !app.isTerminated else { return }
        earlier.app = nil
        // The keys just sent are still on their way.
        pause(0.1)
        Self.activate(app)
    }

    private static func activate(_ app: NSRunningApplication) {
        app.activate()
        _ = set(AXUIElementCreateApplication(app.processIdentifier), kAXFrontmostAttribute, kCFBooleanTrue)
    }

    /// Clicks with the pointer, and puts it back where the person had it.
    func click(at point: CGPoint) throws {
        guard isInFront, lies(under: point) else {
            throw BrowserBridgeError.scriptError(
                "Something else covers that point of \(name), so nothing was clicked.")
        }
        let source = CGEventSource(stateID: .privateState)
        let pointer = CGEvent(source: nil)?.location
        for type in [CGEventType.mouseMoved, .leftMouseDown, .leftMouseUp] {
            let event = CGEvent(
                mouseEventSource: source, mouseType: type, mouseCursorPosition: point, mouseButton: .left)
            event?.flags = []
            if type != .mouseMoved { event?.setIntegerValueField(.mouseEventClickState, value: 1) }
            event?.post(tap: .cghidEventTap)
            pause(0.02)
        }
        if let pointer { CGWarpMouseCursorPosition(pointer) }
    }

    func element(at point: CGPoint) -> Element? {
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(root, Float(point.x), Float(point.y), &hit) == .success else {
            return nil
        }
        return hit.map(Element.init)
    }

    /// Whether a click at `point` reaches the app, as Accessibility answers what is there. Safari's pages belong to a
    /// WebKit process, and some apps answer nothing; then the app must own the top window there.
    private func lies(under point: CGPoint) -> Bool {
        var hit: AXUIElement?
        var pid: pid_t = 0
        if AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(point.x), Float(point.y), &hit)
            == .success, let hit, AXUIElementGetPid(hit, &pid) == .success
        {
            if pid == app.processIdentifier { return true }
            let owner = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier ?? ""
            guard owner.hasPrefix("com.apple.WebKit.") else { return false }
        }
        // The Dock and the window server keep clear windows over the whole screen.
        let passed = Set(
            NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").map(\.processIdentifier))
        let top = OhmMacComputerWindow.onScreen().first {
            $0.bounds.contains(point) && !passed.contains($0.pid)
                && ($0.pid == app.processIdentifier || NSRunningApplication(processIdentifier: $0.pid) != nil)
        }
        return top?.pid == app.processIdentifier
    }

    func pause(_ seconds: Double) { Thread.sleep(forTimeInterval: seconds) }

    // MARK: - Actions - Accessibility

    private static func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
    }

    private static func values(_ element: AXUIElement, _ names: [String]) -> [AnyObject]? {
        var copied: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(element, names as CFArray, [], &copied) == .success,
            let values = copied as? [AnyObject], values.count == names.count
        else { return nil }
        return values
    }

    private static func element(_ element: AXUIElement, _ name: String) -> Element? {
        guard let value = attribute(element, name), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return Element(native: value as! AXUIElement)
    }

    private static func elements(_ element: AXUIElement, _ name: String) -> [Element] {
        asElements(attribute(element, name))
    }

    private static func asElements(_ value: AnyObject?) -> [Element] {
        (value as? [AXUIElement] ?? []).map(Element.init)
    }

    private static func asWindow(_ element: Element) -> Element? {
        string(element.native, kAXRoleAttribute) == kAXWindowRole ? element : nil
    }

    private static func string(_ element: AXUIElement, _ name: String) -> String? {
        attribute(element, name) as? String
    }

    private static func actions(of element: AXUIElement) -> [String] {
        var actions: CFArray?
        return AXUIElementCopyActionNames(element, &actions) == .success ? actions as? [String] ?? [] : []
    }

    /// Whether `element` is part of a web page.
    private static func isInPage(_ element: AXUIElement) -> Bool {
        var names: CFArray?
        return AXUIElementCopyAttributeNames(element, &names) == .success
            && (names as? [String])?.contains("AXDOMIdentifier") == true
    }

    private static func isSettable(_ element: AXUIElement, _ name: String) -> Bool {
        var isSettable: DarwinBoolean = false
        return AXUIElementIsAttributeSettable(element, name as CFString, &isSettable) == .success
            && isSettable.boolValue
    }

    private static func set(_ element: AXUIElement, _ name: String, _ value: CFTypeRef) -> Bool {
        AXUIElementSetAttributeValue(element, name as CFString, value) == .success
    }

    private static func frame(_ element: AXUIElement) -> CGRect? {
        frame(position: attribute(element, kAXPositionAttribute), size: attribute(element, kAXSizeAttribute))
    }

    private static func frame(position: AnyObject?, size: AnyObject?) -> CGRect? {
        var origin = CGPoint.zero
        var extent = CGSize.zero
        guard let position, CFGetTypeID(position) == AXValueGetTypeID(),
            let size, CFGetTypeID(size) == AXValueGetTypeID(),
            AXValueGetValue(position as! AXValue, .cgPoint, &origin),
            AXValueGetValue(size as! AXValue, .cgSize, &extent)
        else { return nil }
        return CGRect(origin: origin, size: extent)
    }
}

/// A window on screen, as the window server lists it.
struct OhmMacComputerWindow {
    // MARK: - Variables

    let id: CGWindowID
    let pid: pid_t
    let layer: Int
    let bounds: CGRect
    /// Only known once Ohm may record the screen.
    let title: String?

    // MARK: - Actions

    /// Every visible window, frontmost first.
    static func onScreen() -> [OhmMacComputerWindow] {
        let listed = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
        return (listed as? [[String: Any]] ?? []).compactMap { info in
            guard let id = info[kCGWindowNumber as String] as? CGWindowID,
                let pid = info[kCGWindowOwnerPID as String] as? pid_t,
                let box = info[kCGWindowBounds as String] as? NSDictionary,
                let bounds = CGRect(dictionaryRepresentation: box),
                (info[kCGWindowAlpha as String] as? Double ?? 1) > 0
            else { return nil }
            return OhmMacComputerWindow(
                id: id, pid: pid, layer: info[kCGWindowLayer as String] as? Int ?? 0, bounds: bounds,
                title: info[kCGWindowName as String] as? String)
        }
    }
}
