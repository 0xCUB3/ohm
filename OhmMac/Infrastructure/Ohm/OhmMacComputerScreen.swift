import AppKit
import ApplicationServices
import Carbon.HIToolbox
import OhmAgentRuntime
import Synchronization

/// One running app as `ComputerHand` sees and works it, through Accessibility and Core Graphics.
struct OhmMacComputerScreen: ComputerScreen {
    // MARK: - Static Variables

    static let panelService = "com.apple.appkit.xpc.openAndSavePanelService"
    private static let responsiblePID = symbol(
        "responsibility_get_pid_responsible_for_pid", as: (@convention(c) (pid_t) -> pid_t).self)
    private static let describing = Mutex<Set<pid_t>>([])
    private static let secureField = "AXSecureTextField"
    private static let webArea = "AXWebArea"
    private static let pending = Mutex(OhmComputerFocus())
    /// Wait for a pause before borrowing the foreground or the hardware pointer.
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
        .keyDown, .flagsChanged, .mouseMoved, .leftMouseDown, .leftMouseDragged, .rightMouseDown, .rightMouseDragged,
        .otherMouseDown, .otherMouseDragged, .scrollWheel,
    ]
    private static let frontProcess = symbol(
        "GetFrontProcess", as: (@convention(c) (UnsafeMutablePointer<ProcessSerialNumber>) -> OSStatus).self)
    private static let processID = symbol(
        "GetProcessPID",
        as: (@convention(c) (UnsafePointer<ProcessSerialNumber>, UnsafeMutablePointer<pid_t>) -> OSStatus).self)
    private static let axWindowID = symbol(
        "_AXUIElementGetWindow", as: (@convention(c) (AXUIElement, UnsafeMutablePointer<CGWindowID>) -> AXError).self)

    /// Window-server frontmost app (avoids main-thread lag and self-AX deadlocks).
    private static var frontApp: NSRunningApplication? {
        var process = ProcessSerialNumber()
        var pid: pid_t = 0
        guard let frontProcess, let processID, frontProcess(&process) == noErr, processID(&process, &pid) == noErr
        else { return NSWorkspace.shared.frontmostApplication }
        return NSRunningApplication(processIdentifier: pid)
    }

    // MARK: - Types

    struct Element: Hashable {
        let native: AXUIElement
        static func == (one: Self, other: Self) -> Bool { CFEqual(one.native, other.native) }
        func hash(into hasher: inout Hasher) { hasher.combine(CFHash(native)) }
    }

    private struct FilePanel {
        let owner: OhmMacComputerWindow
        let display: OhmMacComputerWindow
        let input: OhmMacComputerWindow
        let root: AXUIElement
        let controls: Element
    }

    private final class Earlier {
        let foregroundOwner = UUID()
        var isCancelled: @Sendable () -> Bool = { false }
        var focus: OhmComputerFocus.Borrowed?
        var windows = 0
        var pointed: ContinuousClock.Instant?
        var eventNumber = 1

        func takeEventNumber() -> Int {
            defer { eventNumber += 1 }
            return eventNumber
        }
    }

    // MARK: - Variables

    let app: NSRunningApplication
    let targetWindowID: CGWindowID?
    private let agentID: UUID?
    private let root: AXUIElement
    private let earlier = Earlier()
    private var name: String { app.localizedName ?? "The app" }
    var isInFront: Bool {
        guard let front = Self.frontApp else { return false }
        return front == app || front.processIdentifier == filePanel?.input.pid
    }
    var focused: Element? { keyboardFocus(in: filePanel) }
    var menuBar: Element? { Self.element(root, kAXMenuBarAttribute) }
    var hasOpenedSomething: Bool { windowCount > earlier.windows }
    private var windowCount: Int {
        OhmMacComputerWindow.onScreen().count { $0.pid == app.processIdentifier && $0.bounds.height > 24 }
    }
    private var activeWindow: Element? {
        Self.element(root, kAXFocusedWindowAttribute) ?? Self.element(root, kAXMainWindowAttribute)
    }
    var defaultButton: Element? {
        (filePanel?.controls ?? activeWindow).flatMap { Self.element($0.native, kAXDefaultButtonAttribute) }
    }
    var isInSight: Bool {
        guard let window = displayWindow, window.isOnScreen else { return false }
        let box = window.bounds
        let windows = OhmMacComputerWindow.onScreen()
        return Self.sightSamples.contains { x in
            Self.sightSamples.contains { y in
                window.isInSight(at: CGPoint(x: box.minX + box.width * x, y: box.minY + box.height * y), among: windows)
            }
        }
    }
    var workingWindow: OhmMacComputerWindow? {
        if let targetWindowID {
            return OhmMacComputerWindow.all(of: app.processIdentifier).first(where: { $0.id == targetWindowID })
        }
        return filePanel?.owner ?? activeWindow.flatMap(listed)
            ?? OhmMacComputerWindow.windows(of: app.processIdentifier).first
    }
    private var isBuiltOnChromium: Bool {
        let folder = app.bundleURL?.appending(path: "Contents/Frameworks").path ?? ""
        return (try? FileManager.default.contentsOfDirectory(atPath: folder))?.contains {
            $0.hasSuffix(" Framework.framework")
        } == true
    }

    // AppKit can display a sheet in the client while its controls and events belong to an offscreen
    // window of the same size in the XPC service. The client keeps the lease, even in Go to Folder.
    private var filePanel: FilePanel? {
        let pid = app.processIdentifier
        let services = NSRunningApplication.runningApplications(withBundleIdentifier: Self.panelService).filter {
            $0.bundleURL?.path.hasPrefix("/System/Library/") == true
                && Self.responsiblePID?($0.processIdentifier) == pid
        }
        guard !services.isEmpty, let active = activeWindow else { return nil }
        let sheet = Self.string(active.native, kAXRoleAttribute) == kAXSheetRole
        let owner = sheet ? Self.element(active.native, kAXWindowAttribute) : active
        let windows = OhmMacComputerWindow.all()
        // Standalone Open and Save dialogs can sit above the normal window layer.
        let clientWindows = windows.filter { $0.pid == pid }
        guard let owner, let host = listed(owner, among: clientWindows),
            targetWindowID == nil || targetWindowID == host.id
        else {
            return nil
        }
        let attached =
            sheet
            ? active
            : Self.elements(owner.native, kAXChildrenAttribute).first {
                Self.string($0.native, kAXRoleAttribute) == kAXSheetRole
            }
        let proxy = attached ?? active
        guard let bounds = Self.frame(proxy.native) else { return nil }
        let visible = listed(proxy, among: clientWindows)
        let candidates = services.compactMap { service -> FilePanel? in
            let servicePID = service.processIdentifier
            let serviceRoot = AXUIElementCreateApplication(servicePID)
            let dialog =
                Self.element(serviceRoot, kAXFocusedWindowAttribute)
                ?? Self.element(serviceRoot, kAXMainWindowAttribute)
            let focusedID = dialog.flatMap(Self.windowID)
            guard
                let input = Self.panelWindow(
                    windows, servicePID: servicePID, matching: bounds, focusedID: focusedID,
                    floating: attached == nil && Self.frontApp == service)
            else { return nil }
            if let dialog, focusedID == nil {
                guard let frame = Self.frame(dialog.native), Self.isSame(frame, input.bounds) else { return nil }
            }
            let controls =
                dialog ?? Self.elements(serviceRoot, kAXWindowsAttribute).first {
                    Self.windowID($0) == input.id
                } ?? proxy
            let display = input.isOnScreen ? input : visible
            guard let display, display.isOnScreen, Self.isSame(display.bounds, input.bounds) else { return nil }
            return FilePanel(
                owner: host, display: display, input: input, root: serviceRoot,
                controls: controls)
        }
        return candidates.count == 1 ? candidates.first : nil
    }

    var displayWindow: OhmMacComputerWindow? { filePanel?.display ?? workingWindow }
    var panelWindowID: CGWindowID? { filePanel?.input.id }

    // MARK: - Initializers

    init(_ app: NSRunningApplication, targetWindowID: CGWindowID? = nil, agentID: UUID? = nil) {
        self.app = app
        self.targetWindowID = targetWindowID
        self.agentID = agentID
        root = AXUIElementCreateApplication(app.processIdentifier)
    }

    func setCancellationCheck(_ check: @escaping @Sendable () -> Bool) { earlier.isCancelled = check }

    // MARK: - Actions - Open and Save panels

    static func panelWindow(
        _ windows: [OhmMacComputerWindow], servicePID: pid_t, matching bounds: CGRect,
        focusedID: CGWindowID?, floating: Bool
    ) -> OhmMacComputerWindow? {
        let matches = windows.filter { window in
            acceptsPanel(
                sameService: window.pid == servicePID, sameBounds: isSame(window.bounds, bounds),
                floating: floating && window.isOnScreen,
                hasFocus: focusedID == window.id, focusKnown: focusedID != nil)
        }
        return matches.count == 1 ? matches.first : nil
    }

    // gdp: law Ignore panels of other apps: result implies sameService
    // gdp: law Never take another focused window: (result && focusKnown) implies hasFocus
    // gdp: law No unbound panel: result implies (sameBounds || (floating && hasFocus))
    private static func acceptsPanel(
        sameService: Bool, sameBounds: Bool, floating: Bool, hasFocus: Bool, focusKnown: Bool
    ) -> Bool {
        return sameService && ((sameBounds && (!focusKnown || hasFocus)) || (floating && hasFocus))
    }

    private static func windowID(_ element: Element) -> CGWindowID? {
        var id: CGWindowID = 0
        guard axWindowID?(element.native, &id) == .success, id != kCGNullWindowID else { return nil }
        return id
    }

    func lease(for id: Int) -> OhmMacComputerWindow? {
        if let panel = filePanel, Int(panel.display.id) == id || Int(panel.owner.id) == id { return panel.owner }
        return OhmMacComputerWindow.windows(of: app.processIdentifier).first { Int($0.id) == id }
    }

    // MARK: - Actions - Reading

    func roots() -> [Element] {
        if let panel = filePanel { return [panel.controls] }
        var windows: [Element] = []
        var menuBars: [Element] = []
        for child in Self.elements(root, kAXChildrenAttribute) {
            if Self.string(child.native, kAXRoleAttribute) == kAXMenuBarRole {
                menuBars.append(child)
            } else {
                windows.append(child)
            }
        }
        if let targetWindowID {
            guard
                let leased = OhmMacComputerWindow.all(of: app.processIdentifier)
                    .first(where: { $0.id == targetWindowID }),
                let axWindow = window(id: targetWindowID, filling: leased.bounds, title: leased.title)
            else { return [] }
            let extras = Self.element(root, kAXExtrasMenuBarAttribute).map {
                Self.elements($0.native, kAXChildrenAttribute)
            }
            return [axWindow] + menuBars + (extras ?? [])
        }
        if windows.isEmpty, let main = Self.element(root, kAXMainWindowAttribute) { windows.append(main) }
        let extras = Self.element(root, kAXExtrasMenuBarAttribute).map {
            Self.elements($0.native, kAXChildrenAttribute)
        }
        let first = Self.element(root, kAXFocusedWindowAttribute).flatMap(windows.firstIndex) ?? 0
        let ordered = windows.dropFirst(first).prefix(1) + windows.prefix(first) + windows.dropFirst(first + 1)
        return ordered + menuBars + (extras ?? [])
    }

    func window(id: CGWindowID? = nil, filling bounds: CGRect, title: String?) -> Element? {
        // A visible sheet can be AXFocusedWindow without being in AXWindows. Resolve it by ID
        // for the screenshot scanner as well, so it scans the actual panel before and after capture.
        if let id, let panel = filePanel, panel.display.id == id, Self.isSame(panel.display.bounds, bounds) {
            guard !Self.elements(panel.controls.native, kAXChildrenAttribute).isEmpty else { return nil }
            return panel.controls
        }
        if app.bundleIdentifier == Self.panelService, let id, let active = activeWindow,
            Self.windowID(active) == id, !Self.elements(active.native, kAXChildrenAttribute).isEmpty
        {
            return active
        }
        guard let windows = Self.checkedElements(root, kAXWindowsAttribute) else { return nil }
        var unmatched: [Element] = []
        if let id, let getWindow = Self.axWindowID {
            var matched: [Element] = []
            for window in windows {
                var windowID: CGWindowID = 0
                if getWindow(window.native, &windowID) == .success {
                    if windowID == id { matched.append(window) }
                } else {
                    unmatched.append(window)
                }
            }
            if !matched.isEmpty { return matched.count == 1 ? matched[0] : nil }
            if unmatched.isEmpty { return nil }
        } else {
            unmatched = windows
        }
        return Self.pickWindow(
            unmatched, frame: { Self.frame($0.native) },
            title: { Self.string($0.native, kAXTitleAttribute) }, matching: bounds, title: title)
    }

    func requireLeasedWindow() throws -> OhmMacComputerWindow? {
        guard let targetWindowID else { return nil }
        guard let found = workingWindow ?? filePanel?.owner else {
            throw BrowserBridgeError.scriptError(
                "windowId \(targetWindowID) is no longer open for \(name). Use computer windows.")
        }
        return found
    }

    private func listed(_ window: Element) -> OhmMacComputerWindow? {
        listed(window, among: OhmMacComputerWindow.all(of: app.processIdentifier))
    }

    private func listed(_ window: Element, among all: [OhmMacComputerWindow]) -> OhmMacComputerWindow? {
        if let getWindow = Self.axWindowID {
            var windowID: CGWindowID = 0
            if getWindow(window.native, &windowID) == .success {
                return all.first { $0.id == windowID }
            }
        }
        guard let frame = Self.frame(window.native) else { return nil }
        return Self.pickWindow(
            all, frame: { $0.bounds }, title: { $0.title },
            matching: frame, title: Self.string(window.native, kAXTitleAttribute))
    }

    func read(_ element: Element) -> ComputerReading<Element>? {
        guard let values = Self.values(element.native, Self.readAttributes), let role = values[0] as? String,
            Self.isAbsentOrValue(values[1]), Self.isTitleReadable(values[2]),
            Self.isAbsentOrValue(values[7]), Self.isAbsentOrValue(values[8]),
            let children = Self.decodeChildren(values[9])
        else {
            return nil
        }
        // File icons sometimes report AXFailure for their description. Cover the whole icon
        // instead of treating it as readable or losing the rest of the sheet.
        let coverIcon =
            role == kAXImageRole && children.isEmpty && Self.axError(in: values[3]) == .failure
            && (app.bundleIdentifier == Self.panelService || filePanel != nil)
        guard coverIcon || Self.isTitleReadable(values[3]) else { return nil }
        let subrole = values[1] as? String
        let name = [values[2], values[3], role == kAXButtonRole ? values[1] : nil].lazy
            .compactMap { $0 as? String }.first { !$0.isEmpty }
        var reading = ComputerReading(role: role, name: name, children: children)
        reading.isEnabled = values[4] as? Bool != false
        reading.isFocused = values[5] as? Bool == true
        reading.isOpen = values[6] as? Bool == true
        reading.isSecure = coverIcon || role == Self.secureField || subrole == Self.secureField
        reading.isWindowControl = subrole.map(Self.windowControls.contains) ?? false
        reading.frame = Self.frame(position: values[7], size: values[8])
        // Each column in a file browser is a list. Offscreen entries can exhaust the tree
        // budget before the Open and Cancel buttons or the next column are reached.
        if role == kAXListRole, !children.isEmpty,
            let visible = Self.checkedElements(element.native, kAXVisibleChildrenAttribute), !visible.isEmpty,
            app.bundleIdentifier == Self.panelService || filePanel != nil
        {
            reading.children = visible
            reading.hiddenRows = max(0, children.count - visible.count)
        }
        if let attribute = Self.rowHolders[role], !keepRowsInView(&reading, of: element, attribute) { return nil }
        return reading
    }

    private func keepRowsInView(
        _ reading: inout ComputerReading<Element>, of element: Element, _ attribute: String
    ) -> Bool {
        guard let visible = Self.checkedElements(element.native, attribute) else { return false }
        guard !visible.isEmpty else { return true }
        guard let rows = Self.checkedElements(element.native, kAXRowsAttribute),
            let columns = Self.checkedElements(element.native, kAXColumnsAttribute)
        else { return false }
        var excluded = Set(rows)
        let rowCount = excluded.count
        excluded.formUnion(columns)
        reading.children = reading.children.filter { !excluded.contains($0) } + visible
        reading.hiddenRows = max(0, rowCount - visible.count)
        return true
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

    func owns(_ element: Element) -> Bool {
        if let panel = filePanel {
            if Self.element(panel.root, kAXFocusedUIElementAttribute) == element { return true }
            return sequence(first: element, next: parent).prefix(32).contains {
                $0 == panel.controls || Self.windowID($0) == panel.input.id
            }
        }
        guard let targetWindowID else { return true }
        guard let elementWindow = Self.window(of: element) else { return false }
        if let getWindow = Self.axWindowID {
            var windowID: CGWindowID = 0
            if getWindow(elementWindow.native, &windowID) == .success {
                return windowID == targetWindowID
            }
        }
        return listed(elementWindow)?.id == targetWindowID
    }

    func reveal(_ element: Element) -> Bool {
        guard owns(element) else { return false }
        return AXUIElementPerformAction(element.native, "AXScrollToVisible" as CFString) == .success
    }

    func scroll(_ element: Element, _ direction: ComputerDirection) -> Bool {
        guard owns(element) else { return false }
        let axis =
            direction == .left || direction == .right ? kAXHorizontalScrollBarAttribute : kAXVerticalScrollBarAttribute
        let bar = Self.element(element.native, axis)
        let before = bar.flatMap { Self.double($0.native, kAXValueAttribute) }
        func moved() -> Bool { bar.flatMap { Self.double($0.native, kAXValueAttribute) } != before }
        let didAct: Bool
        if let action = Self.pageActions[direction] {
            if AXUIElementPerformAction(element.native, action as CFString) == .success,
                before == nil || wait(attempts: 15, until: moved)
            {
                return true
            }
            didAct = postScroll(direction, on: element)
        } else {
            didAct =
                bar.map { Self.set($0.native, kAXValueAttribute, (direction == .top ? 0 : 1) as NSNumber) } ?? false
        }
        return didAct && (before == nil || wait(attempts: 15, until: moved))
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
        let panel = filePanel
        if targetWindowID != nil || panel != nil {
            guard let leased = panel?.input ?? workingWindow,
                let frame, leased.bounds.contains(CGPoint(x: frame.midX, y: frame.midY))
            else { return false }
            event.location = CGPoint(x: frame.midX, y: frame.midY)
            event.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: Int64(leased.id))
            event.setIntegerValueField(
                .mouseEventWindowUnderMousePointerThatCanHandleThisEvent, value: Int64(leased.id))
        } else if let frame {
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
        event.postToPid(panel?.input.pid ?? app.processIdentifier)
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
        focused == element
            || (isInFront || filePanel != nil) && owns(element)
                && Self.set(element.native, kAXFocusedAttribute, kCFBooleanTrue)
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
        guard filePanel == nil, flags.contains(.maskCommand), let character = stroke.character,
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
        let pid = try checkKeyboard()
        for (index, character) in text.enumerated() {
            if index > 0, index % 20 == 0, try checkKeyboard() != pid {
                throw BrowserBridgeError.scriptError("The keyboard target changed. Read the tree again.")
            }
            try post(ComputerStroke(keyCode: 0), to: pid, text: Array(character.utf16.prefix(20)))
            if index % 20 == 19 { pause(0.01) }
        }
        pause(0.01)
    }

    func send(_ stroke: ComputerStroke) throws {
        try post(stroke, to: checkKeyboard(), text: [])
        pause(0.01)
    }

    private func keyboardFocus(in panel: FilePanel?) -> Element? {
        if let panel, let field = Self.element(panel.root, kAXFocusedUIElementAttribute) { return field }
        return Self.element(root, kAXFocusedUIElementAttribute)
    }

    func checkKeyboardWindow() throws { try checkKeyboardWindow(in: filePanel) }

    private func checkKeyboardWindow(in panel: FilePanel?) throws {
        guard let leased = try requireLeasedWindow() else { return }
        guard panel != nil || activeWindow.flatMap(listed)?.id == leased.id else {
            throw BrowserBridgeError.scriptError(
                "Window \(leased.id) does not have \(name)'s keyboard. Choose a field by ref or request front.")
        }
    }

    private func checkCancellation() throws {
        if earlier.isCancelled() { throw CancellationError() }
        try Task.checkCancellation()
    }

    private func checkKeyboard() throws -> pid_t {
        try checkCancellation()
        var panel = filePanel
        try checkKeyboardWindow(in: panel)
        try refuseSecureKeyboard(in: panel)
        // A newly opened background sheet may not have a key window yet. Activating the
        // client alone changes the tree and can look like the shortcut already worked.
        if let pending = panel, !isInFront, Self.element(pending.root, kAXFocusedWindowAttribute) == nil {
            try bringForward(for: nil)
            guard wait(attempts: 25, until: { Self.element(pending.root, kAXFocusedWindowAttribute) != nil }),
                let ready = filePanel, ready.input.id == pending.input.id
            else { throw BrowserBridgeError.scriptError("The file panel did not take the keyboard.") }
            try checkCancellation()
            try refuseSecureKeyboard(in: ready)
            panel = ready
        }
        return panel?.input.pid ?? app.processIdentifier
    }

    private func refuseSecureKeyboard(in panel: FilePanel?) throws {
        guard !IsSecureEventInputEnabled(), keyboardFocus(in: panel).map(isSecure) != true else {
            throw BrowserBridgeError.unsupportedAction(
                "A password field has the keyboard. Computer use never types there; ask the user to.")
        }
    }

    private func post(_ stroke: ComputerStroke, to pid: pid_t, text: [UInt16]) throws {
        let source = CGEventSource(stateID: .privateState)
        for isDown in [true, false] {
            guard let event = CGEvent(keyboardEventSource: source, virtualKey: stroke.keyCode, keyDown: isDown) else {
                throw BrowserBridgeError.scriptError("macOS refused the key.")
            }
            event.flags = event.flags.intersection([.maskNumericPad, .maskSecondaryFn])
                .union(CGEventFlags(rawValue: stroke.flags))
            if !text.isEmpty { event.keyboardSetUnicodeString(stringLength: text.count, unicodeString: text) }
            event.postToPid(pid)
        }
    }

    // MARK: - Actions - Working Behind

    func post(_ click: ComputerClick, at point: CGPoint, on element: Element?) throws -> Bool {
        try checkCancellation()
        let window: OhmMacComputerWindow?
        if let panel = filePanel {
            guard panel.input.bounds.contains(point) else { return false }
            window = panel.input
        } else if let targetWindowID {
            guard let leased = try requireLeasedWindow() else { return false }
            guard leased.bounds.contains(point) else {
                throw BrowserBridgeError.scriptError(
                    "\(Int(point.x)), \(Int(point.y)) is not inside windowId \(targetWindowID) of \(name).")
            }
            window = leased
        } else {
            window =
                element.flatMap(Self.window(of:)).flatMap(listed).flatMap({
                    $0.bounds.contains(point) ? $0 : nil
                }) ?? targetWindow(where: { $0.bounds.contains(point) })
        }
        guard let window else { return false }
        try post(click, at: CGPoint(x: point.x - window.bounds.minX, y: point.y - window.bounds.minY), in: window)
        return true
    }

    static func windowLocalLocation(for topLeft: CGPoint, windowHeight: CGFloat) -> CGPoint {
        CGPoint(x: topLeft.x, y: windowHeight - topLeft.y)
    }

    static func shouldRestoreCursor(lastPosted: CGPoint?, current: CGPoint?, userInterrupted: Bool) -> Bool {
        guard !userInterrupted, let lastPosted, let current else { return false }
        return hypot(current.x - lastPosted.x, current.y - lastPosted.y) <= 8
    }

    static func selectTargetWindow(
        targetWindowID: CGWindowID?, pid: pid_t, onScreen: [OhmMacComputerWindow], allOfPID: [OhmMacComputerWindow],
        where matches: (OhmMacComputerWindow) -> Bool
    ) -> OhmMacComputerWindow? {
        if let targetWindowID {
            return allOfPID.first { $0.pid == pid && $0.id == targetWindowID && matches($0) }
        }
        return onScreen.first { $0.pid == pid && matches($0) }
    }

    private func targetWindow(where matches: (OhmMacComputerWindow) -> Bool) -> OhmMacComputerWindow? {
        if let panel = filePanel { return matches(panel.input) ? panel.input : nil }
        let allOfPID = targetWindowID == nil ? [] : OhmMacComputerWindow.all(of: app.processIdentifier)
        let onScreen = targetWindowID == nil ? OhmMacComputerWindow.onScreen() : []
        if let hit = Self.selectTargetWindow(
            targetWindowID: targetWindowID, pid: app.processIdentifier, onScreen: onScreen, allOfPID: allOfPID,
            where: matches)
        {
            return hit
        }
        guard targetWindowID == nil else { return nil }
        return workingWindow.flatMap { matches($0) ? $0 : nil }
    }

    private func mouseEvent(
        _ type: NSEvent.EventType, at place: CGPoint, in window: OhmMacComputerWindow,
        flags: NSEvent.ModifierFlags, count: Int = 1, pressure: Float
    ) -> CGEvent? {
        NSEvent.mouseEvent(
            with: type, location: Self.windowLocalLocation(for: place, windowHeight: window.bounds.height),
            modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: Int(window.id),
            context: nil, eventNumber: earlier.takeEventNumber(), clickCount: count, pressure: pressure)?.cgEvent
    }

    private func post(_ click: ComputerClick, at place: CGPoint, in window: OhmMacComputerWindow) throws {
        let flags = NSEvent.ModifierFlags(rawValue: UInt(click.flags))
        for count in 1...click.count {
            try checkCancellation()
            guard
                let down = mouseEvent(
                    click.isRight ? .rightMouseDown : .leftMouseDown, at: place, in: window, flags: flags,
                    count: count, pressure: 1),
                let up = mouseEvent(
                    click.isRight ? .rightMouseUp : .leftMouseUp, at: place, in: window, flags: flags,
                    count: count, pressure: 0)
            else { throw BrowserBridgeError.scriptError("macOS refused the click.") }
            down.postToPid(window.pid)
            pause(0.02)
            up.postToPid(window.pid)
            pause(0.02)
        }
    }

    func postDrag(from start: CGPoint, to end: CGPoint, flags: UInt64) throws -> Bool {
        try checkCancellation()
        _ = try requireLeasedWindow()
        guard let window = targetWindow(where: { $0.bounds.contains(start) && $0.bounds.contains(end) }) else {
            return false
        }
        let modifiers = NSEvent.ModifierFlags(rawValue: UInt(flags))
        func makeEvent(_ type: NSEvent.EventType, at screenPoint: CGPoint, pressure: Float) -> CGEvent? {
            mouseEvent(
                type, at: CGPoint(x: screenPoint.x - window.bounds.minX, y: screenPoint.y - window.bounds.minY),
                in: window, flags: modifiers, pressure: pressure)
        }
        guard let down = makeEvent(.leftMouseDown, at: start, pressure: 1),
            let up = makeEvent(.leftMouseUp, at: end, pressure: 0)
        else { return false }
        down.postToPid(window.pid)
        var last = start
        defer {
            let release = last == end ? up : makeEvent(.leftMouseUp, at: last, pressure: 0) ?? up
            release.postToPid(window.pid)
        }
        pause(0.05)
        for step in 1...16 {
            try checkCancellation()
            let p = CGFloat(step) / 16
            let point = CGPoint(x: start.x + (end.x - start.x) * p, y: start.y + (end.y - start.y) * p)
            guard let drag = makeEvent(.leftMouseDragged, at: point, pressure: 1) else {
                throw BrowserBridgeError.scriptError("macOS interrupted the drag.")
            }
            drag.postToPid(window.pid)
            last = point
            pause(0.015)
        }
        pause(0.05)
        return true
    }

    // MARK: - Actions - Coming Forward

    func raise(_ window: OhmMacComputerWindow) {
        if let element = self.window(id: window.id, filling: window.bounds, title: window.title) {
            AXUIElementPerformAction(element.native, kAXRaiseAction as CFString)
        }
    }

    /// A new action on the borrowed app can start before the previous return timer fires. Keep the original
    /// recipient and hold the foreground mutex through the action, even if it only needs Accessibility this time.
    func continueForeground() throws {
        guard Self.pending.withLock({ $0.target == app }) else { return }
        try ForegroundMutex.shared.acquireSync(owner: earlier.foregroundOwner, isCancelled: earlier.isCancelled)
        earlier.focus = Self.takeReturn(for: app)
        if earlier.focus == nil { ForegroundMutex.shared.release(owner: earlier.foregroundOwner) }
    }

    func bringForward(for element: Element?) throws {
        try ForegroundMutex.shared.acquireSync(owner: earlier.foregroundOwner, isCancelled: earlier.isCancelled)
        try checkCancellation()
        let leased = try requireLeasedWindow()
        let window = leased == nil ? element.flatMap(Self.window(of:)) : nil
        let needsRaise =
            leased.map { filePanel == nil && activeWindow.flatMap(listed)?.id != $0.id }
            ?? (window != nil && window != activeWindow)
        if !isInFront || needsRaise { try waitForPause() }
        earlier.windows = windowCount
        let previous = Self.frontApp
        if let previous, previous != app {
            let original = Self.takeReturn(for: previous)?.previous ?? previous
            earlier.focus = .init(previous: original, target: app, began: .now, windows: earlier.windows)
        }
        if needsRaise, let leased {
            raise(leased)
        } else if needsRaise, let window {
            AXUIElementPerformAction(window.native, kAXRaiseAction as CFString)
        }
        if !isInFront {
            _ = Self.set(root, kAXFrontmostAttribute, kCFBooleanTrue)
            guard wait(attempts: 25, until: { isInFront }) else {
                throw BrowserBridgeError.scriptError("\(name) did not come to the front, so nothing was done.")
            }
        }
    }

    private static var quiet: Double {
        activityEvents.map { CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: $0) }.min() ?? 0
    }

    private func waitForPause() throws {
        for _ in 0..<100 {
            try checkCancellation()
            if Self.quiet > Self.personPause { return }
            pause(0.1)
        }
        throw BrowserBridgeError.scriptError(
            "The user is active, and \(name) takes this only in front, so nothing was done. Try again later.")
    }

    /// Also called by the PID queue on cancellation, failure, or a continuation that needed no new activation.
    func stepBack() {
        defer { ForegroundMutex.shared.releaseAll(owner: earlier.foregroundOwner) }
        guard let focus = earlier.focus else { return }
        earlier.focus = nil
        guard isInFront, windowCount <= focus.windows else { return }
        let id = Self.pending.withLock { $0.schedule(focus) }
        let target = focus.target
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + .milliseconds(650)) {
            try? ForegroundMutex.shared.withSyncLock {
                guard let focus = Self.takeReturn(for: target, id: id) else { return }
                _ = focus.previous.activate(options: [])
            }
        }
    }

    private static func takeReturn(for app: NSRunningApplication, id: UUID? = nil) -> OhmComputerFocus.Borrowed? {
        let focus = pending.withLock { $0.take(for: app, id: id) }
        guard let focus, !app.isTerminated, !focus.previous.isTerminated else { return nil }
        let opened = OhmMacComputerScreen(app).windowCount > focus.windows
        guard
            OhmComputerFocus.mayReturn(
                sameTarget: frontApp == app, quiet: quiet >= (.now - focus.began) / .seconds(1), opened: opened)
        else { return nil }
        return focus
    }

    func click(at point: CGPoint, _ click: ComputerClick) throws {
        if let leased = try filePanel?.display ?? requireLeasedWindow(), !leased.bounds.contains(point) {
            throw BrowserBridgeError.scriptError(
                "\(Int(point.x)), \(Int(point.y)) is not inside windowId \(leased.id) of \(name).")
        }
        let types: [CGEventType] = click.isRight ? [.rightMouseDown, .rightMouseUp] : [.leftMouseDown, .leftMouseUp]
        try withPointer(at: point, flags: click.flags) { post in
            for count in 1...click.count { for type in types { try post(type, point, count) } }
        }
    }

    func drag(from start: CGPoint, to end: CGPoint, flags: UInt64) throws {
        try Task.checkCancellation()
        if let leased = try filePanel?.display ?? requireLeasedWindow(),
            !leased.bounds.contains(start) || !leased.bounds.contains(end)
        {
            throw BrowserBridgeError.scriptError(
                "Drag coordinates must stay inside windowId \(leased.id) of \(name).")
        }
        try withPointer(at: start, endingAt: end, flags: flags) { post in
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
        at start: CGPoint, endingAt end: CGPoint? = nil, flags: UInt64,
        work: (_ post: (CGEventType, CGPoint, Int) throws -> Void) throws -> Void
    ) throws {
        try ForegroundMutex.shared.withSyncLock(
            owner: earlier.foregroundOwner, isCancelled: earlier.isCancelled
        ) {
            try waitForPause()
            try checkReach(start)
            if let end { try checkReach(end) }
            let source = CGEventSource(stateID: .privateState)
            let pointer = CGEvent(source: nil)?.location
            var lastPosted: CGPoint?
            var lastPostedAt: ContinuousClock.Instant?
            var heldButton: (type: CGEventType, button: CGMouseButton, place: CGPoint)?
            var userInterrupted = false
            defer {
                if let heldButton {
                    CGEvent(
                        mouseEventSource: source, mouseType: heldButton.type,
                        mouseCursorPosition: CGEvent(source: nil)?.location ?? heldButton.place,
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
                try checkCancellation()
                guard isInFront else {
                    userInterrupted = true
                    throw BrowserBridgeError.scriptError("The foreground app changed, so the pointer action stopped.")
                }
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
                guard
                    let event = CGEvent(
                        mouseEventSource: source, mouseType: type, mouseCursorPosition: place, mouseButton: button)
                else { throw BrowserBridgeError.scriptError("macOS refused the pointer event.") }
                event.flags = CGEventFlags(rawValue: flags)
                if type != .mouseMoved { event.setIntegerValueField(.mouseEventClickState, value: Int64(count)) }
                event.post(tap: .cghidEventTap)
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
        let window = displayWindow
        if gesture == .type, let window,
            frame.width >= window.bounds.width * 0.85, frame.height >= window.bounds.height * 0.85
        {
            return
        }
        let agentID = self.agentID
        DispatchQueue.main.async { OhmUsedApps.shared.show(gesture, at: frame, in: window, by: agentID) }
        if window?.isOnScreen == true, earlier.pointed.map({ .now - $0 > .seconds(1) }) ?? true {
            pause(OhmAgentPointerView.lead / .seconds(1))
        }
        earlier.pointed = .now
    }

    func element(at point: CGPoint) -> Element? {
        if let panel = filePanel {
            guard panel.input.bounds.contains(point) else { return nil }
            var hit: AXUIElement?
            for source in [panel.root, root] {
                if AXUIElementCopyElementAtPosition(source, Float(point.x), Float(point.y), &hit) == .success, let hit {
                    let candidate = Element(native: hit)
                    if owns(candidate) { return candidate }
                }
            }
            return nil
        }
        if let targetWindowID {
            guard
                let leased = OhmMacComputerWindow.all(of: app.processIdentifier)
                    .first(where: { $0.id == targetWindowID }),
                leased.bounds.contains(point)
            else { return nil }
            var hit: AXUIElement?
            guard AXUIElementCopyElementAtPosition(root, Float(point.x), Float(point.y), &hit) == .success, let hit
            else { return nil }
            let candidate = Element(native: hit)
            guard let owner = Self.window(of: candidate).flatMap(listed), owner.id == targetWindowID else {
                return nil
            }
            return candidate
        }
        var hit: AXUIElement?
        return AXUIElementCopyElementAtPosition(root, Float(point.x), Float(point.y), &hit) == .success
            ? hit.map(Element.init) : nil
    }

    private func lies(under point: CGPoint) -> Bool {
        var hit: AXUIElement?
        var pid: pid_t = 0
        let windows = OhmMacComputerWindow.onScreen()
        if let targetWindowID = filePanel?.display.id ?? targetWindowID {
            let passed = Set(
                NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock")
                    .map(\.processIdentifier))
            return windows.first {
                $0.bounds.contains(point) && !passed.contains($0.pid) && !$0.isPointer
                    && ($0.pid == app.processIdentifier || NSRunningApplication(processIdentifier: $0.pid) != nil)
            }?.id == targetWindowID
        }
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
    static func pickWindow<W>(
        _ windows: [W], frame: (W) -> CGRect?, title: (W) -> String?, matching bounds: CGRect, title wanted: String?
    ) -> W? {
        let same = windows.filter { frame($0).map { isSame($0, bounds) } == true }
        guard same.count == 1, let candidate = same.first else { return nil }
        if let wanted {
            guard title(candidate) == wanted else { return nil }
        } else {
            guard (title(candidate) ?? "").isEmpty else { return nil }
        }
        return candidate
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
    static func axError(in value: AnyObject?) -> AXError? {
        guard let value, CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        var error: AXError = .success
        guard AXValueGetType(value as! AXValue) == .axError, AXValueGetValue(value as! AXValue, .axError, &error)
        else { return nil }
        return error
    }
    static func isBenignAXError(_ error: AXError) -> Bool {
        error == .noValue || error == .attributeUnsupported
    }
    static func isAbsentOrValue(_ value: AnyObject?) -> Bool {
        guard let error = axError(in: value) else { return true }
        return isBenignAXError(error)
    }
    private static func isTitleReadable(_ value: AnyObject?) -> Bool {
        guard let error = axError(in: value) else { return true }
        return isBenignAXError(error) || error == .notImplemented
    }
    static func decodeChildren(_ value: AnyObject?) -> [Element]? {
        if let error = axError(in: value) {
            return isBenignAXError(error) ? [] : nil
        }
        guard let elements = value as? [AXUIElement] else { return nil }
        return elements.map(Element.init)
    }
    private static func checkedElements(_ element: AXUIElement, _ name: String) -> [Element]? {
        var value: CFTypeRef?
        let error = AXUIElementCopyAttributeValue(element, name as CFString, &value)
        if isBenignAXError(error) { return [] }
        guard error == .success, let elements = value as? [AXUIElement] else { return nil }
        return elements.map(Element.init)
    }
    private static func elements(_ element: AXUIElement, _ name: String) -> [Element] {
        asElements(attribute(element, name))
    }
    private static func asElements(_ value: AnyObject?) -> [Element] {
        decodeChildren(value) ?? []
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
    static func all(of pid: pid_t? = nil) -> [OhmMacComputerWindow] {
        var onScreen: [OhmMacComputerWindow] = []
        var offScreen: [OhmMacComputerWindow] = []
        for window in listed([.optionAll, .excludeDesktopElements], kCGNullWindowID)
        where (pid == nil || window.pid == pid && window.layer == 0)
            && window.bounds.width > 40 && window.bounds.height > 40
        {
            if window.isOnScreen { onScreen.append(window) } else { offScreen.append(window) }
        }
        return onScreen + offScreen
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

    private final class SyncWaiter: @unchecked Sendable { let semaphore = DispatchSemaphore(value: 0) }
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
        if state.withLock({ acquireLocked(&$0, owner: owner) }) { return }
        try Task.checkCancellation()
        let waiterID = UUID()
        let cancelFlag = Mutex(false)
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                let result: Result<Bool, CancellationError> = state.withLock { state in
                    if cancelFlag.withLock({ $0 }) { return .failure(CancellationError()) }
                    if acquireLocked(&state, owner: owner) { return .success(true) }
                    state.waiters.append(Waiter(id: waiterID, owner: owner, kind: .async(continuation)))
                    return .success(false)
                }
                switch result {
                case .success(true): continuation.resume()
                case .success(false): break
                case .failure(let error): continuation.resume(throwing: error)
                }
            }
        } onCancel: {
            cancelFlag.withLock { $0 = true }
            if case .async(let continuation)? = state.withLock({ removeWaiter(id: waiterID, from: &$0)?.kind }) {
                continuation.resume(throwing: CancellationError())
            }
        }
        if cancelFlag.withLock({ $0 }) {
            release(owner: owner)
            throw CancellationError()
        }
    }

    func acquireSync(owner: UUID, isCancelled: () -> Bool = { false }) throws {
        if state.withLock({ acquireLocked(&$0, owner: owner) }) { return }
        if isCancelled() { throw CancellationError() }
        let waiterID = UUID()
        let syncWaiter = SyncWaiter()
        let acquired = state.withLock { state -> Bool in
            if acquireLocked(&state, owner: owner) { return true }
            state.waiters.append(Waiter(id: waiterID, owner: owner, kind: .sync(syncWaiter)))
            return false
        }
        if acquired { return }
        while syncWaiter.semaphore.wait(timeout: .now() + .milliseconds(25)) == .timedOut {
            guard isCancelled() else { continue }
            if state.withLock({ removeWaiter(id: waiterID, from: &$0) }) == nil { release(owner: owner) }
            throw CancellationError()
        }
        if isCancelled() {
            release(owner: owner)
            throw CancellationError()
        }
    }

    func release(owner: UUID) { release(owner: owner, all: false) }
    func releaseAll(owner: UUID) { release(owner: owner, all: true) }

    private func release(owner: UUID, all: Bool) {
        let next = state.withLock { state -> Waiter? in
            guard state.owner == owner else { return nil }
            state.depth = all ? 0 : state.depth - 1
            guard state.depth == 0, !state.waiters.isEmpty else {
                if state.depth == 0 { state.owner = nil }
                return nil
            }
            let waiter = state.waiters.removeFirst()
            state.owner = waiter.owner
            state.depth = 1
            return waiter
        }
        guard let next else { return }
        switch next.kind {
        case .async(let continuation): continuation.resume()
        case .sync(let syncWaiter): syncWaiter.semaphore.signal()
        }
    }

    private func acquireLocked(_ state: inout State, owner: UUID) -> Bool {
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

    private func removeWaiter(id: UUID, from state: inout State) -> Waiter? {
        guard let index = state.waiters.firstIndex(where: { $0.id == id }) else { return nil }
        return state.waiters.remove(at: index)
    }
}
