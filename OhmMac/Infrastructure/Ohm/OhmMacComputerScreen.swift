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

    private final class Earlier {
        let foregroundOwner = UUID()
        var isCancelled: @Sendable () -> Bool = { false }
        var app: NSRunningApplication?
        var windows = 0
        var pointed: ContinuousClock.Instant?
        var eventNumber = 1

        func takeEventNumber() -> Int {
            defer { eventNumber += 1 }
            return eventNumber
        }
    }

    // MARK: - Static Variables

    private static let describing = Mutex<Set<pid_t>>([])
    private static let secureField = "AXSecureTextField"
    private static let webArea = "AXWebArea"
    /// Leaves the person at least 0.6s pause before an app comes forward over theirs.
    private static let personPause = 1.6
    private static let sightSamples: [CGFloat] = [0.05, 0.5, 0.95]
    private static let windowControls: Set<String> = [
        kAXCloseButtonSubrole, kAXMinimizeButtonSubrole, kAXZoomButtonSubrole, kAXFullScreenButtonSubrole,
    ]
    /// Omits value so a password field's value is never requested.
    private static let readAttributes = [
        kAXRoleAttribute, kAXSubroleAttribute, kAXTitleAttribute, kAXDescriptionAttribute, kAXEnabledAttribute,
        kAXFocusedAttribute, kAXSelectedAttribute, kAXPositionAttribute, kAXSizeAttribute, kAXChildrenAttribute,
    ]
    private static let rowHolders = [kAXTableRole: kAXVisibleRowsAttribute, kAXOutlineRole: kAXVisibleRowsAttribute]
    private static let pageActions: [ComputerDirection: String] = [
        .up: "AXScrollUpByPage", .down: "AXScrollDownByPage",
        .left: "AXScrollLeftByPage", .right: "AXScrollRightByPage",
    ]
    private static let menuAttributes = [
        kAXMenuItemCmdCharAttribute, kAXMenuItemCmdModifiersAttribute, kAXEnabledAttribute, kAXChildrenAttribute,
    ]
    private static let switchRoles: Set<String> = [kAXCheckBoxRole, kAXRadioButtonRole, kAXDisclosureTriangleRole]
    private static let switchValues = ["on": true, "true": true, "1": true, "off": false, "false": false, "0": false]
    private static let rangeAttributes = [kAXMinValueAttribute, kAXMaxValueAttribute]
    private static let activityEvents: [CGEventType] = [
        .keyDown, .flagsChanged, .leftMouseDown, .leftMouseDragged, .rightMouseDown, .scrollWheel,
    ]
    private static let frontProcess = symbol(
        "GetFrontProcess", as: (@convention(c) (UnsafeMutablePointer<ProcessSerialNumber>) -> OSStatus).self)
    private static let processID = symbol(
        "GetProcessPID",
        as: (@convention(c) (UnsafePointer<ProcessSerialNumber>, UnsafeMutablePointer<pid_t>) -> OSStatus).self)

    /// Window-server frontmost app (avoids main-thread lag and self-AX deadlocks).
    private static var frontApp: NSRunningApplication? {
        var process = ProcessSerialNumber()
        var pid: pid_t = 0
        guard let frontProcess, let processID, frontProcess(&process) == noErr, processID(&process, &pid) == noErr
        else { return NSWorkspace.shared.frontmostApplication }
        return NSRunningApplication(processIdentifier: pid)
    }

    // MARK: - Variables

    let app: NSRunningApplication
    private let targetWindowID: CGWindowID?
    private let agentID: UUID?
    private let root: AXUIElement
    private let earlier = Earlier()
    private var name: String { app.localizedName ?? "The app" }
    var foregroundOwner: UUID { earlier.foregroundOwner }
    var isInFront: Bool { Self.frontApp?.processIdentifier == app.processIdentifier }
    var focused: Element? { Self.element(root, kAXFocusedUIElementAttribute) }
    var menuBar: Element? { Self.element(root, kAXMenuBarAttribute) }
    var hasOpenedSomething: Bool { windowCount > earlier.windows }
    private var windowCount: Int {
        OhmMacComputerWindow.onScreen().count { $0.pid == app.processIdentifier && $0.bounds.height > 24 }
    }
    private var activeWindow: Element? {
        Self.element(root, kAXFocusedWindowAttribute) ?? Self.element(root, kAXMainWindowAttribute)
    }
    var defaultButton: Element? { activeWindow.flatMap { Self.element($0.native, kAXDefaultButtonAttribute) } }
    var isInSight: Bool {
        guard let window = workingWindow, window.isOnScreen else { return false }
        let box = window.bounds
        let windows = OhmMacComputerWindow.onScreen()
        return Self.sightSamples.contains { x in
            Self.sightSamples.contains { y in
                window.isInSight(
                    at: CGPoint(x: box.minX + box.width * x, y: box.minY + box.height * y), among: windows)
            }
        }
    }
    var workingWindow: OhmMacComputerWindow? {
        if let targetWindowID,
            let found = OhmMacComputerWindow.all(of: app.processIdentifier).first(where: { $0.id == targetWindowID })
        {
            return found
        }
        return activeWindow.flatMap(listed) ?? OhmMacComputerWindow.windows(of: app.processIdentifier).first
    }
    private var isBuiltOnChromium: Bool {
        let folder = app.bundleURL?.appending(path: "Contents/Frameworks").path ?? ""
        return (try? FileManager.default.contentsOfDirectory(atPath: folder))?
            .contains { $0.hasSuffix(" Framework.framework") } == true
    }

    // MARK: - Initializers

    init(_ app: NSRunningApplication, targetWindowID: CGWindowID? = nil, agentID: UUID? = nil) {
        self.app = app
        self.targetWindowID = targetWindowID
        self.agentID = agentID
        root = AXUIElementCreateApplication(app.processIdentifier)
    }

    func setCancellationCheck(_ check: @escaping @Sendable () -> Bool) {
        earlier.isCancelled = check
    }

    func releaseForeground() {
        ForegroundMutex.shared.releaseAll(owner: earlier.foregroundOwner)
    }

    // MARK: - Actions - Reading

    func roots() -> [Element] {
        let children = Self.elements(root, kAXChildrenAttribute)
        let isMenuBar = children.map { Self.string($0.native, kAXRoleAttribute) == kAXMenuBarRole }
        let elsewhere = isMenuBar.contains(false) ? nil : Self.element(root, kAXMainWindowAttribute)
        let extras = Self.element(root, kAXExtrasMenuBarAttribute).map {
            Self.elements($0.native, kAXChildrenAttribute)
        }
        let windows = zip(children, isMenuBar).filter { !$1 }.map(\.0)
        let first = Self.element(root, kAXFocusedWindowAttribute).flatMap(windows.firstIndex) ?? 0
        return windows.dropFirst(first).prefix(1) + windows.prefix(first) + windows.dropFirst(first + 1)
            + [elsewhere].compactMap(\.self) + zip(children, isMenuBar).filter { $1 }.map(\.0) + (extras ?? [])
    }

    func window(filling bounds: CGRect, title: String?) -> Element? {
        Self.pickWindow(
            Self.elements(root, kAXWindowsAttribute), frame: { Self.frame($0.native) },
            title: { Self.string($0.native, kAXTitleAttribute) }, matching: bounds, title: title)
    }

    private func listed(_ window: Element) -> OhmMacComputerWindow? {
        guard let frame = Self.frame(window.native) else { return nil }
        return Self.pickWindow(
            OhmMacComputerWindow.all(of: app.processIdentifier), frame: { $0.bounds }, title: { $0.title },
            matching: frame, title: Self.string(window.native, kAXTitleAttribute))
    }

    func read(_ element: Element) -> ComputerReading<Element>? {
        guard let values = Self.values(element.native, Self.readAttributes), let role = values[0] as? String else {
            return nil
        }
        let subrole = values[1] as? String
        let name = [values[2], values[3], role == kAXButtonRole ? values[1] : nil].lazy
            .compactMap { $0 as? String }.first { !$0.isEmpty }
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

    private func keepRowsInView(_ reading: inout ComputerReading<Element>, of element: Element, _ attribute: String) {
        let visible = Self.elements(element.native, attribute)
        guard !visible.isEmpty else { return }
        let rows = Set(Self.elements(element.native, kAXRowsAttribute))
        let columns = Set(Self.elements(element.native, kAXColumnsAttribute))
        reading.children = reading.children.filter { !rows.contains($0) && !columns.contains($0) } + visible
        reading.hiddenRows = max(0, rows.count - visible.count)
    }

    func value(of element: Element) -> String? {
        let value = Self.attribute(element.native, kAXValueAttribute)
        let text = value as? String ?? (value as? NSNumber)?.stringValue
        guard text?.isEmpty != false, let whole = editorRange(of: element) else { return text }
        return Self.parameterized(element.native, "AXStringForTextMarkerRange", whole) as? String ?? text
    }

    private func editorRange(of element: Element) -> CFTypeRef? {
        guard Self.string(element.native, kAXRoleAttribute) == Self.webArea,
            Self.isSettable(element.native, kAXValueAttribute)
        else { return nil }
        return Self.parameterized(element.native, "AXTextMarkerRangeForUIElement", element.native)
    }

    func describeFully() -> Bool {
        guard isBuiltOnChromium else { return false }
        _ = Self.describing.withLock { $0.insert(app.processIdentifier) }
        if Self.set(root, "AXManualAccessibility", kCFBooleanTrue) { return true }
        return AXUIElementSetAttributeValue(root, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
            != .attributeUnsupported
    }

    func describeBriefly() { Self.describeBriefly(app.processIdentifier) }
    static func describeBriefly() { for pid in describing.withLock({ $0 }) { describeBriefly(pid) } }

    private static func describeBriefly(_ pid: pid_t) {
        guard describing.withLock({ $0.remove(pid) }) != nil else { return }
        let root = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(root, 0.3)
        for name in ["AXManualAccessibility", "AXEnhancedUserInterface"] { _ = set(root, name, kCFBooleanFalse) }
    }

    // MARK: - Actions - Controls

    func press(_ element: Element) -> Bool {
        let actions = Self.actions(of: element.native)
        return [kAXPressAction, kAXPickAction].first(where: actions.contains)
            .map { Self.performAction($0, on: element) } ?? false
    }

    func select(_ element: Element) -> Bool {
        Self.string(element.native, kAXRoleAttribute) == kAXRowRole
            && Self.isSettable(element.native, kAXSelectedAttribute)
            && Self.set(element.native, kAXSelectedAttribute, kCFBooleanTrue)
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
        return Self.actions(of: element.native).contains(name) && Self.performAction(name, on: element)
    }

    func reveal(_ element: Element) -> Bool {
        AXUIElementPerformAction(element.native, "AXScrollToVisible" as CFString) == .success
    }

    func scroll(_ element: Element, _ direction: ComputerDirection) -> Bool {
        let bar = Self.element(
            element.native,
            direction == .left || direction == .right ? kAXHorizontalScrollBarAttribute : kAXVerticalScrollBarAttribute)
        let before = bar.flatMap { Self.double($0.native, kAXValueAttribute) }
        func moved() -> Bool { bar.flatMap { Self.double($0.native, kAXValueAttribute) } != before }
        if let action = Self.pageActions[direction] {
            if AXUIElementPerformAction(element.native, action as CFString) == .success {
                if before == nil || wait(attempts: 15, until: moved) { return true }
            }
            guard postScroll(direction, on: element) else { return false }
            return before == nil || wait(attempts: 15, until: moved)
        }
        guard let bar, Self.set(bar.native, kAXValueAttribute, (direction == .top ? 0 : 1) as NSNumber) else {
            return false
        }
        return before == nil || wait(attempts: 15, until: moved)
    }

    private func postScroll(_ direction: ComputerDirection, on element: Element) -> Bool {
        let frame = Self.frame(element.native)
        let vertical = Int32(min(max(((frame?.height ?? 300) * 0.8).rounded(), 120), 600))
        let horizontal = Int32(min(max(((frame?.width ?? 300) * 0.8).rounded(), 120), 600))
        let delta: (dx: Int32, dy: Int32) =
            switch direction {
            case .up: (0, vertical)
            case .down: (0, -vertical)
            case .left: (horizontal, 0)
            case .right: (-horizontal, 0)
            case .top, .bottom: (0, 0)
            }
        guard delta.dx != 0 || delta.dy != 0,
            let event = CGEvent(
                scrollWheelEvent2Source: CGEventSource(stateID: .privateState), units: .pixel, wheelCount: 2,
                wheel1: delta.dy, wheel2: delta.dx, wheel3: 0)
        else { return false }
        if let frame {
            event.location = CGPoint(x: frame.midX, y: frame.midY)
            if let window = Self.window(of: element).flatMap(listed) {
                event.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: Int64(window.id))
                event.setIntegerValueField(
                    .mouseEventWindowUnderMousePointerThatCanHandleThisEvent, value: Int64(window.id))
            }
        }
        event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        event.setIntegerValueField(.scrollWheelEventPointDeltaAxis1, value: Int64(delta.dy))
        event.setIntegerValueField(.scrollWheelEventPointDeltaAxis2, value: Int64(delta.dx))
        event.postToPid(app.processIdentifier)
        return true
    }

    func set(_ element: Element, to value: String) -> Bool {
        guard let held = Self.double(element.native, kAXValueAttribute) else { return false }
        func now() -> Double { Self.double(element.native, kAXValueAttribute) ?? 0 }
        let plain = value.lowercased().trimmingCharacters(in: .whitespaces)
        if Self.switchRoles.contains(Self.string(element.native, kAXRoleAttribute) ?? "") {
            guard let isOn = Self.switchValues[plain] else { return false }
            if (held != 0) != isOn { _ = press(element) }
            return wait(attempts: 25) { (now() != 0) == isOn }
        }
        guard var wanted = Double(plain.replacingOccurrences(of: "%", with: "")) else { return false }
        let ends = Self.rangeAttributes.map { Self.double(element.native, $0) }
        if let low = ends[0], let high = ends[1], high > low {
            if plain.hasSuffix("%") { wanted = low + (high - low) * wanted / 100 }
            wanted = min(max(wanted, low), high)
        }
        if Self.isSettable(element.native, kAXValueAttribute) {
            _ = Self.set(element.native, kAXValueAttribute, wanted as NSNumber)
            pause(0.05)
        }
        var last = now()
        while last != wanted {
            let action = last < wanted ? kAXIncrementAction : kAXDecrementAction
            guard AXUIElementPerformAction(element.native, action as CFString) == .success else { break }
            pause(0.01)
            let next = now()
            if next == last || (next > wanted) != (last > wanted) { break }
            last = next
        }
        return now() != held || held == wanted
    }

    func selectText(_ text: String?, in element: Element) -> Bool {
        if text == nil, let whole = editorRange(of: element) {
            return Self.set(element.native, "AXSelectedTextMarkerRange", whole)
        }
        guard let held = value(of: element) as NSString?, Self.isSettable(element.native, kAXSelectedTextRangeAttribute)
        else { return false }
        let found = text.map { held.range(of: $0) } ?? NSRange(location: 0, length: held.length)
        guard found.location != NSNotFound else { return false }
        var range = CFRange(location: found.location, length: found.length)
        return AXValueCreate(.cfRange, &range).map { Self.set(element.native, kAXSelectedTextRangeAttribute, $0) }
            ?? false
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
        (isInFront || !Self.isInPage(element.native)) && Self.set(element.native, kAXFocusedAttribute, kCFBooleanTrue)
    }
    func isSecure(_ element: Element) -> Bool {
        Self.string(element.native, kAXSubroleAttribute) == Self.secureField
            || Self.string(element.native, kAXRoleAttribute) == Self.secureField
    }

    func insert(_ text: String, into element: Element) -> Bool {
        guard !IsSecureEventInputEnabled() else { return false }
        guard Self.isInPage(element.native) else {
            return insertAtCaret(text, in: element) || replaceValue(of: element, with: text)
        }
        return ![kAXTextAreaRole, Self.webArea].contains(Self.string(element.native, kAXRoleAttribute))
            && (replaceValue(of: element, with: text) || insertAtCaret(text, in: element))
    }

    private func insertAtCaret(_ text: String, in element: Element) -> Bool {
        let before = value(of: element)
        guard Self.isSettable(element.native, kAXSelectedTextAttribute),
            Self.set(element.native, kAXSelectedTextAttribute, text as CFString)
        else { return false }
        _ = wait(attempts: 10, step: 0.01) { value(of: element) != before }
        return true
    }

    private func replaceValue(of element: Element, with text: String) -> Bool {
        guard let before = value(of: element) as NSString?, Self.isSettable(element.native, kAXValueAttribute),
            let range = selectedRange(in: element) ?? (before.length == 0 ? NSRange() : nil),
            range.location >= 0, range.length >= 0, range.location + range.length <= before.length
        else { return false }
        return Self.set(
            element.native, kAXValueAttribute, before.replacingCharacters(in: range, with: text) as CFString)
    }

    func pressMenuItem(for stroke: ComputerStroke) -> Bool {
        let flags = CGEventFlags(rawValue: stroke.flags)
        guard flags.contains(.maskCommand), let character = stroke.character,
            let bar = Self.element(root, kAXMenuBarAttribute)
        else { return false }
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
        for (index, character) in text.enumerated() {
            if index % 20 == 0 { try checkKeyboard() }
            try post(ComputerStroke(keyCode: 0), text: Array(character.utf16.prefix(20)))
            if index % 20 == 19 { pause(0.01) }
        }
        pause(0.01)
    }

    func send(_ stroke: ComputerStroke) throws {
        try checkKeyboard()
        try post(stroke, text: [])
        pause(0.01)
    }

    private func checkKeyboard() throws {
        try Task.checkCancellation()
        guard !IsSecureEventInputEnabled(), focused.map(isSecure) != true else {
            throw BrowserBridgeError.unsupportedAction(
                "A password field has the keyboard. Computer use never types there; ask the user to.")
        }
    }

    private func post(_ stroke: ComputerStroke, text: [UInt16]) throws {
        let source = CGEventSource(stateID: .privateState)
        for isDown in [true, false] {
            guard let event = CGEvent(keyboardEventSource: source, virtualKey: stroke.keyCode, keyDown: isDown) else {
                throw BrowserBridgeError.scriptError("macOS refused the key.")
            }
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
        post(ComputerClick(), at: CGPoint(x: -20_000, y: -20_000), in: window)
        pause(0.04)
    }

    func rest() {
        guard !isInFront, let window = workingWindow else { return }
        post(.applicationDeactivated, to: window)
    }

    private func post(_ change: NSEvent.EventSubtype, to window: OhmMacComputerWindow) {
        NSEvent.otherEvent(
            with: .appKitDefined, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: Int(window.id), context: nil, subtype: change.rawValue, data1: 0, data2: 0)?
            .cgEvent?.postToPid(app.processIdentifier)
    }

    func post(_ click: ComputerClick, at point: CGPoint, on element: Element?) throws -> Bool {
        try Task.checkCancellation()
        let windows =
            element.flatMap(Self.window(of:)).map { [listed($0)] }
            ?? OhmMacComputerWindow.onScreen().filter { $0.pid == app.processIdentifier } + [workingWindow]
        guard let window = windows.compactMap(\.self).first(where: { $0.bounds.contains(point) }) else { return false }
        post(click, at: CGPoint(x: point.x - window.bounds.minX, y: point.y - window.bounds.minY), in: window)
        return true
    }

    static func windowLocalLocation(for topLeft: CGPoint, windowHeight: CGFloat) -> CGPoint {
        CGPoint(x: topLeft.x, y: windowHeight - topLeft.y)
    }

    static func shouldRestoreCursor(lastPosted: CGPoint?, current: CGPoint?, userInterrupted: Bool) -> Bool {
        guard !userInterrupted, let lastPosted, let current else { return false }
        return hypot(current.x - lastPosted.x, current.y - lastPosted.y) <= 8
    }

    private func post(_ click: ComputerClick, at place: CGPoint, in window: OhmMacComputerWindow) {
        let location = Self.windowLocalLocation(for: place, windowHeight: window.bounds.height)
        let types: [NSEvent.EventType] =
            click.isRight ? [.rightMouseDown, .rightMouseUp] : [.leftMouseDown, .leftMouseUp]
        for count in 1...click.count {
            for type in types {
                NSEvent.mouseEvent(
                    with: type, location: location, modifierFlags: .init(rawValue: UInt(click.flags)),
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: Int(window.id), context: nil,
                    eventNumber: earlier.takeEventNumber(), clickCount: count,
                    pressure: type == .leftMouseDown
                        || type == .rightMouseDown ? 1 : 0)?.cgEvent?.postToPid(app.processIdentifier)
                pause(0.02)
            }
        }
    }

    private func postDrag(from start: CGPoint, to end: CGPoint, flags: UInt64) throws -> Bool {
        let windows = OhmMacComputerWindow.onScreen().filter { $0.pid == app.processIdentifier } + [workingWindow]
        guard
            let window = windows.compactMap(\.self).first(where: {
                $0.bounds.contains(start) && $0.bounds.contains(end)
            })
        else { return false }
        let modifiers = NSEvent.ModifierFlags(rawValue: UInt(flags))
        func makeEvent(_ type: NSEvent.EventType, at screenPoint: CGPoint, pressure: Float) -> CGEvent? {
            let local = Self.windowLocalLocation(
                for: CGPoint(x: screenPoint.x - window.bounds.minX, y: screenPoint.y - window.bounds.minY),
                windowHeight: window.bounds.height)
            return NSEvent.mouseEvent(
                with: type, location: local, modifierFlags: modifiers,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: Int(window.id), context: nil,
                eventNumber: earlier.takeEventNumber(), clickCount: 1, pressure: pressure)?.cgEvent
        }
        guard let down = makeEvent(.leftMouseDown, at: start, pressure: 1),
            let up = makeEvent(.leftMouseUp, at: end, pressure: 0)
        else { return false }
        down.postToPid(app.processIdentifier)
        pause(0.05)
        for step in 1...16 {
            try Task.checkCancellation()
            let p = CGFloat(step) / 16
            let point = CGPoint(x: start.x + (end.x - start.x) * p, y: start.y + (end.y - start.y) * p)
            makeEvent(.leftMouseDragged, at: point, pressure: 1)?.postToPid(app.processIdentifier)
            pause(0.015)
        }
        pause(0.05)
        up.postToPid(app.processIdentifier)
        return true
    }

    // MARK: - Actions - Coming Forward

    func raise(_ window: OhmMacComputerWindow) {
        if let element = self.window(filling: window.bounds, title: window.title) {
            AXUIElementPerformAction(element.native, kAXRaiseAction as CFString)
        }
    }

    func makeMain(_ window: Element) { _ = Self.set(window.native, kAXMainAttribute, kCFBooleanTrue) }

    func bringForward(for element: Element?) throws {
        try ForegroundMutex.shared.acquireSync(owner: earlier.foregroundOwner, isCancelled: earlier.isCancelled)
        earlier.windows = windowCount
        if !isInFront {
            do {
                try waitForPause()
            } catch {
                ForegroundMutex.shared.release(owner: earlier.foregroundOwner)
                throw error
            }
            earlier.app = Self.frontApp
        }
        if let element, let window = Self.window(of: element) {
            AXUIElementPerformAction(window.native, kAXRaiseAction as CFString)
        }
        guard isInFront || activate(app) else {
            ForegroundMutex.shared.release(owner: earlier.foregroundOwner)
            throw BrowserBridgeError.scriptError(
                "\(name) did not come to the front, so nothing was done. Ask the user to.")
        }
    }

    private func waitForPause() throws {
        for _ in 0..<100 {
            let quiet =
                Self.activityEvents.map {
                    CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: $0)
                }.min() ?? 1
            if quiet > Self.personPause { return }
            if earlier.isCancelled() { throw CancellationError() }
            try Task.checkCancellation()
            pause(0.1)
        }
        throw BrowserBridgeError.scriptError(
            "The user is typing or clicking, and \(name) takes this only in front, so nothing was done. Try again later."
        )
    }

    func stepBack() {
        defer { ForegroundMutex.shared.release(owner: earlier.foregroundOwner) }
        guard isInFront, let app = earlier.app, !app.isTerminated else { return }
        earlier.app = nil
        _ = activate(app)
    }

    private func activate(_ app: NSRunningApplication) -> Bool {
        func isThere() -> Bool { Self.frontApp?.processIdentifier == app.processIdentifier }
        if app.processIdentifier == getpid() {
            DispatchQueue.main.async { NSApp.activate(ignoringOtherApps: true) }
        } else {
            _ = Self.set(AXUIElementCreateApplication(app.processIdentifier), kAXFrontmostAttribute, kCFBooleanTrue)
        }
        if wait(attempts: 15, until: isThere) { return true }
        if let url = app.bundleURL {
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = true
            NSWorkspace.shared.openApplication(at: url, configuration: configuration)
            return wait(attempts: 75, until: isThere)
        }
        return false
    }

    func click(at point: CGPoint, _ click: ComputerClick) throws {
        try checkReach(point)
        let types: [CGEventType] = click.isRight ? [.rightMouseDown, .rightMouseUp] : [.leftMouseDown, .leftMouseUp]
        try withPointer(at: point, flags: click.flags) { post in
            for count in 1...click.count { for type in types { try post(type, point, count) } }
        }
    }

    func drag(from start: CGPoint, to end: CGPoint, flags: UInt64) throws {
        try Task.checkCancellation()
        if try postDrag(from: start, to: end, flags: flags) { return }
        try checkReach(start)
        try checkReach(end)
        try withPointer(at: start, flags: flags) { post in
            try post(.leftMouseDown, start, 1)
            pause(0.1)
            for step in 1...20 {
                let p = CGFloat(step) / 20
                try post(
                    .leftMouseDragged,
                    CGPoint(x: start.x + (end.x - start.x) * p, y: start.y + (end.y - start.y) * p), 1)
            }
            pause(0.15)
            try post(.leftMouseUp, end, 1)
        }
    }

    private func checkReach(_ point: CGPoint) throws {
        _ = wait(attempts: 20) { !isInFront || lies(under: point) }
        guard isInFront, lies(under: point) else {
            let window = OhmMacComputerWindow.onScreen().first { $0.bounds.contains(point) && !$0.isPointer }
            let cover = window.flatMap { NSRunningApplication(processIdentifier: $0.pid)?.localizedName }
            let who = cover == name ? "Another window" : cover ?? "Something else"
            throw BrowserBridgeError.scriptError("\(who) covers that point of \(name), so nothing was clicked.")
        }
    }

    private func withPointer(
        at start: CGPoint, flags: UInt64, work: (_ post: (CGEventType, CGPoint, Int) throws -> Void) throws -> Void
    ) throws {
        try ForegroundMutex.shared.withSyncLock(
            owner: earlier.foregroundOwner, isCancelled: earlier.isCancelled
        ) {
            let source = CGEventSource(stateID: .privateState)
            let pointer = CGEvent(source: nil)?.location
            var lastPosted: CGPoint?
            var lastPostedAt: ContinuousClock.Instant?
            var heldButton: (type: CGEventType, button: CGMouseButton, place: CGPoint)?
            var userInterrupted = false
            defer {
                if let heldButton {
                    CGEvent(
                        mouseEventSource: source, mouseType: heldButton.type, mouseCursorPosition: heldButton.place,
                        mouseButton: heldButton.button)?.post(tap: .cghidEventTap)
                }
                let current = CGEvent(source: nil)?.location
                if let pointer,
                    Self.shouldRestoreCursor(
                        lastPosted: lastPosted, current: current, userInterrupted: userInterrupted)
                {
                    CGWarpMouseCursorPosition(pointer)
                }
            }
            func post(_ type: CGEventType, _ place: CGPoint, _ count: Int) throws {
                if let previous = lastPosted, let postedAt = lastPostedAt {
                    let elapsed = (ContinuousClock.now - postedAt) / .seconds(1)
                    let quiet = CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: .mouseMoved)
                    let current = CGEvent(source: nil)?.location
                    let distance = current.map { hypot($0.x - previous.x, $0.y - previous.y) } ?? 0
                    let hidMoved = elapsed > 0.015 && quiet < elapsed - 0.008
                    if distance > 8 || (hidMoved && distance > 2) {
                        userInterrupted = true
                        throw BrowserBridgeError.scriptError("The user moved the mouse, so the pointer action stopped.")
                    }
                }
                let isRight = type == .rightMouseDown || type == .rightMouseUp
                let button: CGMouseButton = isRight ? .right : .left
                let event = CGEvent(
                    mouseEventSource: source, mouseType: type, mouseCursorPosition: place, mouseButton: button)
                event?.flags = CGEventFlags(rawValue: flags)
                if type != .mouseMoved { event?.setIntegerValueField(.mouseEventClickState, value: Int64(count)) }
                event?.post(tap: .cghidEventTap)
                lastPosted = place
                lastPostedAt = .now
                switch type {
                case .leftMouseDown: heldButton = (.leftMouseUp, .left, place)
                case .rightMouseDown: heldButton = (.rightMouseUp, .right, place)
                case .leftMouseDragged, .rightMouseDragged:
                    if let current = heldButton { heldButton = (current.type, current.button, place) }
                case .leftMouseUp, .rightMouseUp: heldButton = nil
                default: break
                }
                pause(0.02)
            }
            try post(.mouseMoved, start, 0)
            try work(post)
        }
    }

    func show(_ gesture: ComputerGesture, at frame: CGRect) {
        let window = workingWindow
        let agentID = self.agentID
        DispatchQueue.main.async { OhmUsedApps.shared.show(gesture, at: frame, in: window, by: agentID) }
        if window?.isOnScreen == true, earlier.pointed.map({ .now - $0 > .seconds(1) }) ?? true {
            pause(OhmAgentPointerView.lead / .seconds(1))
        }
        earlier.pointed = .now
    }

    func element(at point: CGPoint) -> Element? {
        var hit: AXUIElement?
        return AXUIElementCopyElementAtPosition(root, Float(point.x), Float(point.y), &hit) == .success
            ? hit.map(Element.init) : nil
    }

    private func lies(under point: CGPoint) -> Bool {
        var hit: AXUIElement?
        var pid: pid_t = 0
        let windows = OhmMacComputerWindow.onScreen()
        if !windows.contains(where: { $0.pid == getpid() && $0.bounds.contains(point) }),
            AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(point.x), Float(point.y), &hit)
                == .success, let hit, AXUIElementGetPid(hit, &pid) == .success
        {
            if pid == app.processIdentifier { return true }
            guard (NSRunningApplication(processIdentifier: pid)?.bundleIdentifier ?? "").hasPrefix("com.apple.WebKit.")
            else { return false }
        }
        let passed = Set(
            NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").map(\.processIdentifier))
        return windows.first {
            $0.bounds.contains(point) && !passed.contains($0.pid) && !$0.isPointer
                && ($0.pid == app.processIdentifier || NSRunningApplication(processIdentifier: $0.pid) != nil)
        }?.pid == app.processIdentifier
    }

    private func wait(attempts: Int, step: Double = 0.02, until ready: () -> Bool) -> Bool {
        for _ in 0..<attempts {
            if ready() { return true }
            pause(step)
        }
        return ready()
    }

    func pause(_ seconds: Double) { Thread.sleep(forTimeInterval: seconds) }

    // MARK: - Actions - Accessibility

    private static func symbol<Function>(_ name: String, as type: Function.Type) -> Function? {
        dlsym(UnsafeMutableRawPointer(bitPattern: -2), name).map { unsafeBitCast($0, to: type) }
    }
    private static func performAction(_ name: String, on element: Element) -> Bool {
        let result = AXUIElementPerformAction(element.native, name as CFString)
        return result == .success || result == .cannotComplete
    }
    private static func pickWindow<W>(
        _ windows: [W], frame: (W) -> CGRect?, title: (W) -> String?, matching bounds: CGRect, title wanted: String?
    ) -> W? {
        let same = windows.filter { frame($0).map { isSame($0, bounds) } == true }
        return same.first { title($0) == wanted } ?? same.first
    }
    private static func isSame(_ one: CGRect, _ other: CGRect) -> Bool {
        abs(one.minX - other.minX) < 2 && abs(one.minY - other.minY) < 2
            && abs(one.width - other.width) < 2 && abs(one.height - other.height) < 2
    }
    private static func window(of element: Element) -> Element? {
        Self.element(element.native, kAXWindowAttribute)
            ?? (string(element.native, kAXRoleAttribute) == kAXWindowRole ? element : nil)
    }
    private static func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
    }
    private static func parameterized(_ element: AXUIElement, _ name: String, _ parameter: CFTypeRef) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyParameterizedAttributeValue(element, name as CFString, parameter, &value) == .success
            ? value : nil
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
    private static func double(_ element: AXUIElement, _ name: String) -> Double? {
        (attribute(element, name) as? NSNumber)?.doubleValue
    }
    private static func string(_ element: AXUIElement, _ name: String) -> String? {
        attribute(element, name) as? String
    }
    private static func axNames(
        _ element: AXUIElement, via copy: (AXUIElement, UnsafeMutablePointer<CFArray?>) -> AXError
    ) -> [String] {
        var array: CFArray?
        return copy(element, &array) == .success ? array as? [String] ?? [] : []
    }
    private static func actions(of element: AXUIElement) -> [String] {
        axNames(element, via: AXUIElementCopyActionNames)
    }
    private static func isInPage(_ element: AXUIElement) -> Bool {
        axNames(element, via: AXUIElementCopyAttributeNames).contains("AXDOMIdentifier")
    }
    private static func isSettable(_ element: AXUIElement, _ name: String) -> Bool {
        var settable: DarwinBoolean = false
        return AXUIElementIsAttributeSettable(element, name as CFString, &settable) == .success && settable.boolValue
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
    let title: String?
    let isOnScreen: Bool
    var boundsNow: CGRect { Self.listed(.optionIncludingWindow, id).first?.bounds ?? bounds }
    var isPointer: Bool { OhmPointerPanel.numbers.withLock { $0.contains(Int(id)) } }

    // MARK: - Actions

    func isInSight(at point: CGPoint, among windows: [OhmMacComputerWindow] = onScreen()) -> Bool {
        windows.first { $0.layer == 0 && $0.bounds.contains(point) && !$0.isPointer }?.id == id
    }
    static func onScreen() -> [OhmMacComputerWindow] {
        listed([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
    }
    static func windows(of pid: pid_t) -> [OhmMacComputerWindow] {
        all(of: pid).filter { $0.isOnScreen || $0.title?.isEmpty == false }
    }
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

/// FIFO mutex protecting exclusive foreground activation and HID pointer injection.
/// Background Accessibility and `postToPid` work bypasses this lock and runs concurrently per PID.
final class ForegroundMutex: Sendable {
    // MARK: - Types

    private final class SyncWaiter: @unchecked Sendable {
        let semaphore = DispatchSemaphore(value: 0)
    }

    private enum WaiterKind {
        case async(CheckedContinuation<Void, any Error>)
        case sync(SyncWaiter)
    }

    private struct Waiter {
        let id: UUID
        let owner: UUID
        let kind: WaiterKind
    }

    private struct State {
        var owner: UUID?
        var depth = 0
        var waiters: [Waiter] = []
    }

    // MARK: - Static Variables

    static let shared = ForegroundMutex()

    // MARK: - Variables

    private let state = Mutex(State())

    // MARK: - Actions

    /// Runs async `operation` while holding the mutex in strict FIFO order.
    func withLock<T>(owner: UUID = UUID(), operation: () async throws -> T) async throws -> T {
        try await acquire(owner: owner)
        defer { release(owner: owner) }
        return try await operation()
    }

    /// Runs synchronous `operation` while holding the mutex in strict FIFO order.
    func withSyncLock<T>(
        owner: UUID = UUID(), isCancelled: () -> Bool = { false }, operation: () throws -> T
    ) throws -> T {
        try acquireSync(owner: owner, isCancelled: isCancelled)
        defer { release(owner: owner) }
        return try operation()
    }

    func acquire(owner: UUID) async throws {
        if tryAcquireLocked(owner: owner) { return }
        try Task.checkCancellation()
        let waiterID = UUID()
        let cancelFlag = Mutex(false)
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                let decision = state.withLock { state -> Int in
                    if cancelFlag.withLock({ $0 }) { return 2 }
                    if state.owner == owner {
                        state.depth += 1
                        return 1
                    }
                    if state.owner == nil && state.waiters.isEmpty {
                        state.owner = owner
                        state.depth = 1
                        return 1
                    }
                    state.waiters.append(Waiter(id: waiterID, owner: owner, kind: .async(continuation)))
                    return 0
                }
                if decision == 1 {
                    continuation.resume()
                } else if decision == 2 {
                    continuation.resume(throwing: CancellationError())
                }
            }
        } onCancel: {
            cancelFlag.withLock { $0 = true }
            let cancelled: CheckedContinuation<Void, any Error>? = state.withLock { state in
                guard let index = state.waiters.firstIndex(where: { $0.id == waiterID }) else { return nil }
                let waiter = state.waiters.remove(at: index)
                if case .async(let continuation) = waiter.kind { return continuation }
                return nil
            }
            cancelled?.resume(throwing: CancellationError())
        }
    }

    func acquireSync(owner: UUID, isCancelled: () -> Bool = { false }) throws {
        if tryAcquireLocked(owner: owner) { return }
        if isCancelled() { throw CancellationError() }
        let waiterID = UUID()
        let syncWaiter = SyncWaiter()
        let acquiredImmediately = state.withLock { state -> Bool in
            if state.owner == owner {
                state.depth += 1
                return true
            }
            if state.owner == nil && state.waiters.isEmpty {
                state.owner = owner
                state.depth = 1
                return true
            }
            state.waiters.append(Waiter(id: waiterID, owner: owner, kind: .sync(syncWaiter)))
            return false
        }
        if acquiredImmediately { return }
        while syncWaiter.semaphore.wait(timeout: .now() + .milliseconds(25)) == .timedOut {
            if isCancelled() {
                let removed = state.withLock { state -> Bool in
                    guard let index = state.waiters.firstIndex(where: { $0.id == waiterID }) else { return false }
                    state.waiters.remove(at: index)
                    return true
                }
                if !removed { release(owner: owner) }
                throw CancellationError()
            }
        }
    }

    func release(owner: UUID) {
        let nextToWake = state.withLock { state -> Waiter? in
            guard state.owner == owner else { return nil }
            state.depth -= 1
            if state.depth > 0 { return nil }
            return advanceLocked(&state)
        }
        wake(nextToWake)
    }

    func releaseAll(owner: UUID) {
        let nextToWake = state.withLock { state -> Waiter? in
            guard state.owner == owner else { return nil }
            state.depth = 0
            return advanceLocked(&state)
        }
        wake(nextToWake)
    }

    private func tryAcquireLocked(owner: UUID) -> Bool {
        state.withLock { state in
            if state.owner == owner {
                state.depth += 1
                return true
            }
            if state.owner == nil && state.waiters.isEmpty {
                state.owner = owner
                state.depth = 1
                return true
            }
            return false
        }
    }

    private func advanceLocked(_ state: inout State) -> Waiter? {
        guard !state.waiters.isEmpty else {
            state.owner = nil
            return nil
        }
        let next = state.waiters.removeFirst()
        state.owner = next.owner
        state.depth = 1
        return next
    }

    private func wake(_ waiter: Waiter?) {
        guard let waiter else { return }
        switch waiter.kind {
        case .async(let continuation): continuation.resume()
        case .sync(let syncWaiter): syncWaiter.semaphore.signal()
        }
    }
}
