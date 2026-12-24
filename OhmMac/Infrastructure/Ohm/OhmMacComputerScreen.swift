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

    /// What the hand remembers of a moment ago, such as the app that had the front before this one was brought there.
    private final class Earlier {
        var app: NSRunningApplication?
        /// How many windows and menus this app showed then.
        var windows = 0
        /// When the pointer last moved.
        var pointed: ContinuousClock.Instant?
    }

    // MARK: - Static Variables

    /// The apps describing themselves fully because Ohm asked.
    private static let describing = Mutex<Set<pid_t>>([])

    private static let secureField = "AXSecureTextField"
    private static let webArea = "AXWebArea"
    /// How long the person does nothing before an app comes forward over theirs. macOS says when they last typed twice a
    /// second, and half a second late, so this leaves them at least 0.6 seconds.
    private static let personPause = 1.6
    private static let windowControls: Set<String> = [
        kAXCloseButtonSubrole, kAXMinimizeButtonSubrole, kAXZoomButtonSubrole, kAXFullScreenButtonSubrole,
    ]
    /// What `read` asks for in one trip to the app, in this order. A value isn't among them, because a password
    /// field's is never asked for.
    private static let readAttributes = [
        kAXRoleAttribute, kAXSubroleAttribute, kAXTitleAttribute, kAXDescriptionAttribute, kAXEnabledAttribute,
        kAXFocusedAttribute, kAXSelectedAttribute, kAXPositionAttribute, kAXSizeAttribute, kAXChildrenAttribute,
    ]
    /// What holds rows, most of them out of view, and names the ones in view.
    private static let rowHolders = [kAXTableRole: kAXVisibleRowsAttribute, kAXOutlineRole: kAXVisibleRowsAttribute]
    private static let pageActions: [ComputerDirection: String] = [
        .up: "AXScrollUpByPage", .down: "AXScrollDownByPage", .left: "AXScrollLeftByPage",
        .right: "AXScrollRightByPage",
    ]
    private static let menuAttributes = [
        kAXMenuItemCmdCharAttribute, kAXMenuItemCmdModifiersAttribute, kAXEnabledAttribute, kAXChildrenAttribute,
    ]

    // MARK: - Variables

    let app: NSRunningApplication
    private let root: AXUIElement
    private let earlier = Earlier()

    private var name: String { app.localizedName ?? "The app" }

    var isInFront: Bool { Self.frontApp?.processIdentifier == app.processIdentifier }

    /// The app that has the keyboard at this moment, as the window server says. `NSWorkspace` hears of a change only
    /// through the main thread, seconds late while that is busy. Accessibility would ask Ohm itself while Ohm is in
    /// front, on this thread, where its windows must not answer.
    private static var frontApp: NSRunningApplication? {
        var process = ProcessSerialNumber()
        var pid: pid_t = 0
        guard let frontProcess, let processID, frontProcess(&process) == noErr, processID(&process, &pid) == noErr
        else { return NSWorkspace.shared.frontmostApplication }
        return NSRunningApplication(processIdentifier: pid)
    }

    /// Swift leaves these two out, and nothing else says it on any thread.
    private static let frontProcess = symbol(
        "GetFrontProcess", as: (@convention(c) (UnsafeMutablePointer<ProcessSerialNumber>) -> OSStatus).self)
    private static let processID = symbol(
        "GetProcessPID",
        as: (@convention(c) (UnsafePointer<ProcessSerialNumber>, UnsafeMutablePointer<pid_t>) -> OSStatus).self)

    private static func symbol<Function>(_ name: String, as type: Function.Type) -> Function? {
        dlsym(UnsafeMutableRawPointer(bitPattern: -2), name).map { unsafeBitCast($0, to: type) }
    }

    /// A window behind others in every one of these places is as good as covered.
    var isInSight: Bool {
        guard let window = workingWindow, window.isOnScreen else { return false }
        let windows = OhmMacComputerWindow.onScreen()
        return [0.05, 0.5, 0.95].contains { x in
            [0.05, 0.5, 0.95].contains { y in
                let box = window.bounds
                let place = CGPoint(x: box.minX + box.width * x, y: box.minY + box.height * y)
                return window.isInSight(at: place, among: windows)
            }
        }
    }

    var focused: Element? { Self.element(root, kAXFocusedUIElementAttribute) }

    var defaultButton: Element? {
        (Self.element(root, kAXFocusedWindowAttribute) ?? Self.element(root, kAXMainWindowAttribute)).flatMap {
            Self.element($0.native, kAXDefaultButtonAttribute)
        }
    }

    var menuBar: Element? { Self.element(root, kAXMenuBarAttribute) }

    var hasOpenedSomething: Bool { windowCount > earlier.windows }

    /// The button macOS puts on a shared window is a window of its own, no higher than its title bar.
    private var windowCount: Int {
        OhmMacComputerWindow.onScreen().count { $0.pid == app.processIdentifier && $0.bounds.height > 24 }
    }

    /// The window the app works in: the one it says has the keyboard, or else its frontmost.
    var workingWindow: OhmMacComputerWindow? {
        let windows = OhmMacComputerWindow.windows(of: app.processIdentifier)
        let focused = Self.element(root, kAXFocusedWindowAttribute) ?? Self.element(root, kAXMainWindowAttribute)
        return focused.flatMap(listed) ?? windows.first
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
        // The app leaves out windows in another desktop Space, but still says which one it works in.
        let elsewhere = isMenuBar.contains(false) ? nil : Self.element(root, kAXMainWindowAttribute)
        // An app that lives in the menu bar has its icon there.
        let extras = Self.element(root, kAXExtrasMenuBarAttribute).map {
            Self.elements($0.native, kAXChildrenAttribute)
        }
        // The window it works in leads, which one opened behind others may be.
        let windows = zip(children, isMenuBar).filter { !$1 }.map(\.0)
        let first = Self.element(root, kAXFocusedWindowAttribute).flatMap(windows.firstIndex) ?? 0
        return windows.dropFirst(first).prefix(1) + windows.prefix(first) + windows.dropFirst(first + 1)
            + [elsewhere].compactMap(\.self)
            + zip(children, isMenuBar).filter { $1 }.map(\.0) + (extras ?? [])
    }

    /// The app's window that fills `bounds`. Accessibility gives no window IDs, so it is the one with the same frame,
    /// and title where known.
    func window(filling bounds: CGRect, title: String?) -> Element? {
        let sameFrame = Self.elements(root, kAXWindowsAttribute).filter { window in
            Self.frame(window.native).map { Self.isSame($0, bounds) } == true
        }
        return sameFrame.first { Self.string($0.native, kAXTitleAttribute) == title } ?? sameFrame.first
    }

    /// The same window as the window server lists it. The app says it is one, so it needs no title there.
    private func listed(_ window: Element) -> OhmMacComputerWindow? {
        guard let frame = Self.frame(window.native) else { return nil }
        let sameFrame = OhmMacComputerWindow.all(of: app.processIdentifier).filter { Self.isSame($0.bounds, frame) }
        let title = Self.string(window.native, kAXTitleAttribute)
        return sameFrame.first { $0.title == title } ?? sameFrame.first
    }

    /// Accessibility and the window server round a window's place each in its own way.
    private static func isSame(_ one: CGRect, _ other: CGRect) -> Bool {
        abs(one.minX - other.minX) < 2 && abs(one.minY - other.minY) < 2 && abs(one.width - other.width) < 2
            && abs(one.height - other.height) < 2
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
        if let attribute = Self.rowHolders[role] { keepRowsInView(&reading, of: element, attribute) }
        return reading
    }

    /// Leaves out the rows nobody sees, which can be thousands, and the columns, which hold the same cells again.
    private func keepRowsInView(_ reading: inout ComputerReading<Element>, of element: Element, _ attribute: String) {
        let visible = Self.elements(element.native, attribute)
        guard !visible.isEmpty else { return }
        let rows = Set(Self.elements(element.native, kAXRowsAttribute))
        let columns = Set(Self.elements(element.native, kAXColumnsAttribute))
        reading.children = reading.children.filter { !rows.contains($0) && !columns.contains($0) } + visible
        reading.hiddenRows = max(0, rows.count - visible.count)
    }

    /// A value as a person reads it: text, or a number such as a checkbox's.
    func value(of element: Element) -> String? {
        let value = Self.attribute(element.native, kAXValueAttribute)
        let text = value as? String ?? (value as? NSNumber)?.stringValue
        guard text?.isEmpty != false, let whole = editorRange(of: element) else { return text }
        var held: CFTypeRef?
        AXUIElementCopyParameterizedAttributeValue(
            element.native, "AXStringForTextMarkerRange" as CFString, whole, &held)
        return held as? String ?? text
    }

    /// All of a page that is itself an editor, such as the message in Mail, which has its text in no value.
    private func editorRange(of element: Element) -> CFTypeRef? {
        guard Self.string(element.native, kAXRoleAttribute) == Self.webArea,
            Self.isSettable(element.native, kAXValueAttribute)
        else { return nil }
        var range: CFTypeRef?
        AXUIElementCopyParameterizedAttributeValue(
            element.native, "AXTextMarkerRangeForUIElement" as CFString, element.native, &range)
        return range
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

    func isSelected(_ element: Element) -> Bool {
        Self.attribute(element.native, kAXSelectedAttribute) as? Bool == true
    }

    func perform(_ action: ComputerControlAction, on element: Element) -> Bool {
        let name =
            switch action {
            case .showMenu: kAXShowMenuAction
            case .open: "AXOpen"
            case .cancel: kAXCancelAction
            }
        guard Self.actions(of: element.native).contains(name) else { return false }
        let result = AXUIElementPerformAction(element.native, name as CFString)
        return result == .success || result == .cannotComplete
    }

    func reveal(_ element: Element) -> Bool {
        AXUIElementPerformAction(element.native, "AXScrollToVisible" as CFString) == .success
    }

    func scroll(_ element: Element, _ direction: ComputerDirection) -> Bool {
        let isAcross = direction == .left || direction == .right
        let bar = Self.element(
            element.native, isAcross ? kAXHorizontalScrollBarAttribute : kAXVerticalScrollBarAttribute)
        func place() -> Double? {
            bar.flatMap { Self.attribute($0.native, kAXValueAttribute) as? NSNumber }?.doubleValue
        }
        let before = place()
        if let action = Self.pageActions[direction] {
            guard AXUIElementPerformAction(element.native, action as CFString) == .success else { return false }
        } else {
            guard let bar else { return false }
            let end: CFNumber = (direction == .top ? 0 : 1) as NSNumber
            guard Self.set(bar.native, kAXValueAttribute, end) else { return false }
        }
        // It moves a moment later, and at its end not at all.
        for _ in 0..<15 where before != nil && place() == before { pause(0.02) }
        return before == nil || place() != before
    }

    func set(_ element: Element, to value: String) -> Bool {
        guard let held = Self.attribute(element.native, kAXValueAttribute) as? NSNumber else { return false }
        func now() -> Double { (Self.attribute(element.native, kAXValueAttribute) as? NSNumber)?.doubleValue ?? 0 }
        let plain = value.lowercased().trimmingCharacters(in: .whitespaces)
        let isSwitch =
            [kAXCheckBoxRole, kAXRadioButtonRole, kAXDisclosureTriangleRole].contains(
                Self.string(element.native, kAXRoleAttribute) ?? "")
        if isSwitch {
            guard let isOn = ["on": true, "true": true, "1": true, "off": false, "false": false, "0": false][plain]
            else { return false }
            if (held.doubleValue != 0) != isOn { _ = press(element) }
            for _ in 0..<25 where (now() != 0) != isOn { pause(0.02) }
            return (now() != 0) == isOn
        }
        guard var wanted = Double(plain.replacingOccurrences(of: "%", with: "")) else { return false }
        let ends = [kAXMinValueAttribute, kAXMaxValueAttribute].map {
            (Self.attribute(element.native, $0) as? NSNumber)?.doubleValue
        }
        if let low = ends[0], let high = ends[1], high > low {
            if plain.hasSuffix("%") { wanted = low + (high - low) * wanted / 100 }
            wanted = min(max(wanted, low), high)
        }
        if Self.isSettable(element.native, kAXValueAttribute) {
            _ = Self.set(element.native, kAXValueAttribute, wanted as NSNumber)
            pause(0.05)
        }
        // A stepper only goes step by step, and a slider may keep to its marks.
        var last = now()
        while last != wanted {
            let action = last < wanted ? kAXIncrementAction : kAXDecrementAction
            guard AXUIElementPerformAction(element.native, action as CFString) == .success else { break }
            pause(0.01)
            let next = now()
            if next == last || (next > wanted) != (last > wanted) { break }
            last = next
        }
        return now() != held.doubleValue || held.doubleValue == wanted
    }

    func selectText(_ text: String?, in element: Element) -> Bool {
        if text == nil, let whole = editorRange(of: element) {
            return Self.set(element.native, "AXSelectedTextMarkerRange", whole)
        }
        guard let held = value(of: element) as NSString?,
            Self.isSettable(element.native, kAXSelectedTextRangeAttribute)
        else { return false }
        let found = text.map { held.range(of: $0) } ?? NSRange(location: 0, length: held.length)
        guard found.location != NSNotFound else { return false }
        var range = CFRange(location: found.location, length: found.length)
        guard let native = AXValueCreate(.cfRange, &range) else { return false }
        return Self.set(element.native, kAXSelectedTextRangeAttribute, native)
    }

    func selectedText(in element: Element) -> String? { Self.string(element.native, kAXSelectedTextAttribute) }

    func selectedRange(in element: Element) -> NSRange? {
        var range = CFRange()
        guard let value = Self.attribute(element.native, kAXSelectedTextRangeAttribute),
            CFGetTypeID(value) == AXValueGetTypeID(), AXValueGetValue(value as! AXValue, .cfRange, &range)
        else { return nil }
        return NSRange(location: range.location, length: range.length)
    }

    func parent(of element: Element) -> Element? { Self.element(element.native, kAXParentAttribute) }

    func focus(_ element: Element) -> Bool {
        // Safari comes to the front for a field of a page that gets the keyboard, and gives it none behind.
        guard isInFront || !Self.isInPage(element.native) else { return false }
        return Self.set(element.native, kAXFocusedAttribute, kCFBooleanTrue)
    }

    func isSecure(_ element: Element) -> Bool {
        [kAXSubroleAttribute, kAXRoleAttribute].contains { Self.string(element.native, $0) == Self.secureField }
    }

    func insert(_ text: String, into element: Element) -> Bool {
        guard !IsSecureEventInputEnabled() else { return false }
        // Apps mostly take text at the caret, and only then notice it as typing.
        guard Self.isInPage(element.native) else {
            return insertAtCaret(text, in: element) || replaceValue(of: element, with: text)
        }
        // A web page says it took text at the caret when it didn't, and takes a whole value. An editor in it, which
        // looks the same as any field of several lines, would show the text without its page knowing, so it gets keys.
        return ![kAXTextAreaRole, Self.webArea].contains(Self.string(element.native, kAXRoleAttribute))
            && (replaceValue(of: element, with: text) || insertAtCaret(text, in: element))
    }

    /// Whether the app took it. One that has yet to draw shows it only later.
    private func insertAtCaret(_ text: String, in element: Element) -> Bool {
        let before = value(of: element)
        guard Self.isSettable(element.native, kAXSelectedTextAttribute),
            Self.set(element.native, kAXSelectedTextAttribute, text as CFString)
        else { return false }
        for _ in 0..<10 where value(of: element) == before { pause(0.01) }
        return true
    }

    /// Gives the field a whole value: what it holds, with `text` where the caret is.
    private func replaceValue(of element: Element, with text: String) -> Bool {
        guard let before = value(of: element) as NSString?, Self.isSettable(element.native, kAXValueAttribute) else {
            return false
        }
        guard let range = selectedRange(in: element) ?? (before.length == 0 ? NSRange() : nil) else { return false }
        guard range.location >= 0, range.length >= 0, range.location + range.length <= before.length else {
            return false
        }
        let whole = before.replacingCharacters(in: range, with: text)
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

    /// Types letter by letter, as a person does. Many apps read only the first letter of a key.
    func send(_ text: String) throws {
        for (index, character) in text.enumerated() {
            // An event carries at most 20 UTF-16 units.
            let letter = Array(character.utf16.prefix(20))
            if index % 20 == 0 { try checkKeyboard() }
            try post(ComputerStroke(keyCode: 0), text: letter)
            if index % 20 == 19 { pause(0.01) }
        }
        pause(0.01)
    }

    func send(_ stroke: ComputerStroke) throws {
        try checkKeyboard()
        try post(stroke, text: [])
        pause(0.01)
    }

    /// Throws when a password field has the keyboard.
    private func checkKeyboard() throws {
        try Task.checkCancellation()
        guard !IsSecureEventInputEnabled(), focused.map(isSecure) != true else {
            throw BrowserBridgeError.unsupportedAction(
                "A password field has the keyboard. Computer use never types there; ask the user to.")
        }
    }

    /// Sends one key, or `text` in its place, to the app's process alone.
    private func post(_ stroke: ComputerStroke, text: [UInt16]) throws {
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
    }

    // MARK: - Actions - Working Behind

    func wake() {
        guard !isInFront, let window = workingWindow else { return }
        post(.applicationActivated, to: window)
        // A click on nothing makes it the one with the keyboard. It is far off, because two at an edge resize the window.
        post(ComputerClick(), at: CGPoint(x: -20_000, y: -20_000), in: window)
        pause(0.04)
    }

    func rest() {
        // The person may have come to the app meanwhile, and it is active then.
        guard !isInFront, let window = workingWindow else { return }
        post(.applicationDeactivated, to: window)
    }

    /// What AppKit itself tells an app as it comes to the front or leaves it. Only the app hears it.
    private func post(_ change: NSEvent.EventSubtype, to window: OhmMacComputerWindow) {
        NSEvent.otherEvent(
            with: .appKitDefined, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: Int(window.id), context: nil, subtype: change.rawValue, data1: 0, data2: 0)?
            .cgEvent?.postToPid(app.processIdentifier)
    }

    func post(_ click: ComputerClick, at point: CGPoint, on element: Element?) throws -> Bool {
        try Task.checkCancellation()
        // A control's own window gets it, though another of the app's may lie over that.
        let own = element.flatMap { Self.element($0.native, kAXWindowAttribute) ?? Self.asWindow($0) }
        let windows =
            own.map { [listed($0)] }
            ?? OhmMacComputerWindow.onScreen().filter { $0.pid == app.processIdentifier } + [workingWindow]
        guard let window = windows.compactMap(\.self).first(where: { $0.bounds.contains(point) }) else { return false }
        post(click, at: CGPoint(x: point.x - window.bounds.minX, y: point.y - window.bounds.minY), in: window)
        return true
    }

    /// Posts a click at `place`, from the top left of `window`.
    private func post(_ click: ComputerClick, at place: CGPoint, in window: OhmMacComputerWindow) {
        // AppKit doesn't know another app's window here, and turns the place over by the main screen's height.
        let location = CGPoint(x: place.x, y: CGDisplayBounds(CGMainDisplayID()).height - place.y)
        let types: [NSEvent.EventType] =
            click.isRight ? [.rightMouseDown, .rightMouseUp] : [.leftMouseDown, .leftMouseUp]
        for count in 1...click.count {
            for type in types {
                NSEvent.mouseEvent(
                    with: type, location: location, modifierFlags: .init(rawValue: UInt(click.flags)),
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: Int(window.id), context: nil,
                    eventNumber: 0, clickCount: count, pressure: 1)?.cgEvent?.postToPid(app.processIdentifier)
                pause(0.02)
            }
        }
    }

    // MARK: - Actions - Coming Forward

    /// Puts `window` over the app's others.
    func raise(_ window: OhmMacComputerWindow) {
        guard let element = self.window(filling: window.bounds, title: window.title) else { return }
        AXUIElementPerformAction(element.native, kAXRaiseAction as CFString)
    }

    /// Makes `window` the one keys go to, without bringing the app forward.
    func makeMain(_ window: Element) { _ = Self.set(window.native, kAXMainAttribute, kCFBooleanTrue) }

    /// Brings the app to the front, once the person pauses, and waits until macOS says it is there.
    func bringForward(for element: Element?) throws {
        earlier.windows = windowCount
        if !isInFront {
            try waitForPause()
            earlier.app = Self.frontApp
        }
        if let element, let window = Self.element(element.native, kAXWindowAttribute) ?? Self.asWindow(element) {
            AXUIElementPerformAction(window.native, kAXRaiseAction as CFString)
        }
        guard isInFront || activate(app) else {
            throw BrowserBridgeError.scriptError(
                "\(name) did not come to the front, so nothing was done. Ask the user to.")
        }
    }

    /// Waits until the person neither types, clicks nor scrolls, so none of it lands in the app that comes forward.
    private func waitForPause() throws {
        let kinds: [CGEventType] = [
            .keyDown, .flagsChanged, .leftMouseDown, .leftMouseDragged, .rightMouseDown, .scrollWheel,
        ]
        for _ in 0..<100 {
            let quiet = kinds.map { CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: $0) }.min() ?? 1
            if quiet > Self.personPause { return }
            try Task.checkCancellation()
            pause(0.1)
        }
        throw BrowserBridgeError.scriptError(
            "The user is typing or clicking, and \(name) takes this only in front, so nothing was done. Try again later."
        )
    }

    func stepBack() {
        guard isInFront, let app = earlier.app, !app.isTerminated else { return }
        earlier.app = nil
        _ = activate(app)
    }

    /// Gives `app` the front, and says whether it has it. Accessibility does it at once, where the app listens; macOS
    /// does it for any app, as a click in the Dock would.
    private func activate(_ app: NSRunningApplication) -> Bool {
        func isThere() -> Bool { Self.frontApp?.processIdentifier == app.processIdentifier }
        if app.processIdentifier == getpid() {
            DispatchQueue.main.async { NSApp.activate(ignoringOtherApps: true) }
        } else {
            _ = Self.set(AXUIElementCreateApplication(app.processIdentifier), kAXFrontmostAttribute, kCFBooleanTrue)
        }
        for _ in 0..<15 where !isThere() { pause(0.02) }
        if !isThere(), let url = app.bundleURL {
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = true
            NSWorkspace.shared.openApplication(at: url, configuration: configuration)
            for _ in 0..<75 where !isThere() { pause(0.02) }
        }
        return isThere()
    }

    /// Clicks with the pointer, and puts it back where the person had it.
    func click(at point: CGPoint, _ click: ComputerClick) throws {
        try checkReach(point)
        let types: [CGEventType] = click.isRight ? [.rightMouseDown, .rightMouseUp] : [.leftMouseDown, .leftMouseUp]
        try withPointer(at: point, flags: click.flags) { post in
            for count in 1...click.count {
                for type in types { post(type, point, count) }
            }
        }
    }

    func drag(from start: CGPoint, to end: CGPoint, flags: UInt64) throws {
        try checkReach(start)
        try checkReach(end)
        try withPointer(at: start, flags: flags) { post in
            post(.leftMouseDown, start, 1)
            pause(0.1)
            for step in 1...20 {
                let part = CGFloat(step) / 20
                let place = CGPoint(x: start.x + (end.x - start.x) * part, y: start.y + (end.y - start.y) * part)
                post(.leftMouseDragged, place, 1)
            }
            // What takes a drop looks for a moment first.
            pause(0.15)
            post(.leftMouseUp, end, 1)
        }
    }

    private func checkReach(_ point: CGPoint) throws {
        // Its windows come up a moment after the app does.
        for _ in 0..<20 where isInFront && !lies(under: point) { pause(0.02) }
        guard isInFront, lies(under: point) else {
            let window = OhmMacComputerWindow.onScreen().first { $0.bounds.contains(point) && !$0.isPointer }
            let cover = window.flatMap { NSRunningApplication(processIdentifier: $0.pid)?.localizedName }
            throw BrowserBridgeError.scriptError(
                "\(cover == name ? "Another window" : cover ?? "Something else") covers that point of \(name), so nothing was clicked."
            )
        }
    }

    /// Moves the pointer to `start` and gives `work` what presses it, then puts it back.
    private func withPointer(
        at start: CGPoint, flags: UInt64, work: (_ post: (CGEventType, CGPoint, Int) -> Void) -> Void
    ) throws {
        let source = CGEventSource(stateID: .privateState)
        let pointer = CGEvent(source: nil)?.location
        func post(_ type: CGEventType, _ place: CGPoint, _ count: Int) {
            let isRight = type == .rightMouseDown || type == .rightMouseUp
            let event = CGEvent(
                mouseEventSource: source, mouseType: type, mouseCursorPosition: place,
                mouseButton: isRight ? .right : .left)
            event?.flags = CGEventFlags(rawValue: flags)
            if type != .mouseMoved { event?.setIntegerValueField(.mouseEventClickState, value: Int64(count)) }
            event?.post(tap: .cghidEventTap)
            pause(0.02)
        }
        post(.mouseMoved, start, 0)
        work(post)
        if let pointer { CGWarpMouseCursorPosition(pointer) }
    }

    func show(_ gesture: ComputerGesture, at frame: CGRect) {
        let window = workingWindow
        // One queue keeps the places in order.
        DispatchQueue.main.async { OhmUsedApps.shared.show(gesture, at: frame, in: window) }
        // The person sees where work begins before anything changes there. After that the pointer keeps up by itself.
        if window?.isOnScreen == true, earlier.pointed.map({ .now - $0 > .seconds(1) }) ?? true {
            pause(OhmAgentPointerView.lead / .seconds(1))
        }
        earlier.pointed = .now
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
        let windows = OhmMacComputerWindow.onScreen()
        // Where Ohm has a window, its pointer's included, Accessibility would ask Ohm on this thread.
        if !windows.contains(where: { $0.pid == getpid() && $0.bounds.contains(point) }),
            AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(point.x), Float(point.y), &hit)
                == .success, let hit, AXUIElementGetPid(hit, &pid) == .success
        {
            if pid == app.processIdentifier { return true }
            let owner = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier ?? ""
            guard owner.hasPrefix("com.apple.WebKit.") else { return false }
        }
        // The Dock and the window server keep clear windows over the whole screen.
        let passed = Set(
            NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").map(\.processIdentifier))
        let top = windows.first {
            $0.bounds.contains(point) && !passed.contains($0.pid) && !$0.isPointer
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
struct OhmMacComputerWindow: Equatable {
    // MARK: - Variables

    let id: CGWindowID
    let pid: pid_t
    let layer: Int
    let bounds: CGRect
    /// Only known once Ohm may record the screen.
    let title: String?
    /// False for one that is minimized, hidden or in another desktop Space.
    let isOnScreen: Bool

    /// Where it is by now, as the person may have moved it.
    var boundsNow: CGRect { Self.listed(.optionIncludingWindow, id).first?.bounds ?? bounds }

    // MARK: - Actions

    /// Whether it is the clear window the agent's pointer is drawn in, which covers nothing and takes no click.
    var isPointer: Bool { Int(id) == OhmPointerPanel.number.withLock(\.self) }

    /// Whether nothing covers it at `point`, a place on screen.
    func isInSight(at point: CGPoint, among windows: [OhmMacComputerWindow] = onScreen()) -> Bool {
        windows.first { $0.layer == 0 && $0.bounds.contains(point) && !$0.isPointer }?.id == id
    }

    /// Every visible window, frontmost first.
    static func onScreen() -> [OhmMacComputerWindow] {
        listed([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
    }

    /// The app's windows, those in sight first, without the scraps apps keep for themselves.
    static func windows(of pid: pid_t) -> [OhmMacComputerWindow] {
        all(of: pid).filter { $0.isOnScreen || $0.title?.isEmpty == false }
    }

    /// The app's windows, those in sight first.
    static func all(of pid: pid_t) -> [OhmMacComputerWindow] {
        let all = listed([.optionAll, .excludeDesktopElements], kCGNullWindowID).filter {
            $0.pid == pid && $0.layer == 0 && $0.bounds.width > 40 && $0.bounds.height > 40
        }
        return all.filter(\.isOnScreen) + all.filter { !$0.isOnScreen }
    }

    private static func listed(_ option: CGWindowListOption, _ window: CGWindowID) -> [OhmMacComputerWindow] {
        (CGWindowListCopyWindowInfo(option, window) as? [[String: Any]] ?? []).compactMap { info in
            guard let id = info[kCGWindowNumber as String] as? CGWindowID,
                let pid = info[kCGWindowOwnerPID as String] as? pid_t,
                let box = info[kCGWindowBounds as String] as? NSDictionary,
                let bounds = CGRect(dictionaryRepresentation: box),
                (info[kCGWindowAlpha as String] as? Double ?? 1) > 0
            else { return nil }
            return OhmMacComputerWindow(
                id: id, pid: pid, layer: info[kCGWindowLayer as String] as? Int ?? 0, bounds: bounds,
                title: info[kCGWindowName as String] as? String,
                isOnScreen: info[kCGWindowIsOnscreen as String] as? Bool ?? false)
        }
    }
}
