import AppKit
import ApplicationServices
import Carbon.HIToolbox
import OhmAgentRuntime
@preconcurrency import ScreenCaptureKit

/// Runs the `computer` tool on this Mac's other apps through public macOS
/// APIs: Accessibility reads and presses controls, Core Graphics sends clicks
/// and keys, and ScreenCaptureKit captures one window.
///
/// The dispatcher has already checked that computer use is on and asked the
/// person. This type checks the app it actually resolved: Ohm itself, password
/// managers and security prompts are refused, a `pid` or `windowId` must
/// belong to the named app, and an app that always asks must have been named
/// as such, so the person's answer covered it. Keys are posted to the app's
/// process alone and never into a password field; a click goes out only when
/// the app is what lies under it.
///
/// Accessibility calls wait on the other app, so everything runs on a queue
/// of its own, one action at a time, and never on the main thread.
actor OhmMacComputer {
    // MARK: - Types

    private struct App: Encodable {
        let name: String
        let bundleId: String?
        let pid: pid_t
        let isActive: Bool

        init(_ app: NSRunningApplication) {
            name = app.localizedName ?? ""
            bundleId = app.bundleIdentifier
            pid = app.processIdentifier
            isActive = app.isActive
        }
    }

    /// A screen rectangle in points, from the top left of the main display,
    /// as clicks take it.
    private struct Bounds: Encodable {
        let x, y, width, height: Int

        init(_ rect: CGRect) {
            x = Int(rect.minX.rounded())
            y = Int(rect.minY.rounded())
            width = Int(rect.width.rounded())
            height = Int(rect.height.rounded())
        }
    }

    private struct Window {
        let id: CGWindowID
        let pid: pid_t
        let layer: Int
        let bounds: CGRect
        /// Only known once Ohm may record the screen.
        let title: String?
    }

    private struct WindowReport: Encodable {
        let windowId: CGWindowID
        let app: String
        let bundleId: String?
        let pid: pid_t
        let title: String?
        let bounds: Bounds
    }

    private struct Node: Encodable {
        let ref: String
        let depth: Int
        let role: String
        let name: String?
        let value: String?
        /// Only given when false.
        let enabled: Bool?
        /// Only given when true.
        let focused: Bool?
        /// A password field, whose value is never read.
        let secure: Bool?
        let bounds: Bounds?
    }

    private struct TreeReport: Encodable {
        let app: String
        let pid: pid_t
        let nodes: [Node]
        let truncated: Bool
        let refsExpireInSeconds: Int
    }

    private struct ActionReport: Encodable {
        var ok = true
        let app: String
        let pid: pid_t
        var method: String?
        var detail: String?
    }

    private struct ScreenshotReport: Encodable {
        let base64PNG: String
        let width: Int
        let height: Int
        let windowId: CGWindowID
        let bounds: Bounds
        /// Image pixels for each point of `bounds`.
        let pixelsPerPoint: Double
    }

    private struct Ref {
        let element: AXUIElement
        let pid: pid_t
        let expires: ContinuousClock.Instant
    }

    /// A tree being read, within its limits.
    private struct Walk {
        let maxDepth: Int
        let maxNodes: Int
        let deadline = ContinuousClock.now + .seconds(10)
        var visited = 0
        var nodes: [Node] = []
        var truncated = false
    }

    private typealias Arguments = [String: JSONValue]

    // MARK: - Static Variables

    static let shared = OhmMacComputer()

    /// Where Settings keeps whether agents may use other apps; off until the
    /// person turns it on.
    static let enabledKey = "ohm.cli.computerUseEnabled"

    private static let refLifetime: Duration = .seconds(60)
    private static let maximumImageSide: CGFloat = 2_400
    private static let secureField = "AXSecureTextField"

    private static let keyCodes: [String: Int] = [
        "return": kVK_Return, "enter": kVK_Return, "tab": kVK_Tab, "space": kVK_Space, "escape": kVK_Escape,
        "esc": kVK_Escape, "backspace": kVK_Delete, "delete": kVK_Delete, "forwarddelete": kVK_ForwardDelete,
        "up": kVK_UpArrow, "down": kVK_DownArrow, "left": kVK_LeftArrow, "right": kVK_RightArrow,
        "arrowup": kVK_UpArrow, "arrowdown": kVK_DownArrow, "arrowleft": kVK_LeftArrow, "arrowright": kVK_RightArrow,
        "home": kVK_Home, "end": kVK_End, "pageup": kVK_PageUp, "pagedown": kVK_PageDown,
        "f1": kVK_F1, "f2": kVK_F2, "f3": kVK_F3, "f4": kVK_F4, "f5": kVK_F5, "f6": kVK_F6, "f7": kVK_F7,
        "f8": kVK_F8, "f9": kVK_F9, "f10": kVK_F10, "f11": kVK_F11, "f12": kVK_F12,
    ]
    private static let modifierFlags: [String: CGEventFlags] = [
        "command": .maskCommand, "shift": .maskShift, "option": .maskAlternate, "control": .maskControl,
        "fn": .maskSecondaryFn,
    ]

    /// Whether agents may use other apps now. An isolated launch shares the
    /// installed app's preferences, so there only the launch itself says so.
    static var isEnabled: Bool {
        if ProcessInfo.processInfo.environment["OHM_ENABLE_COMPUTER_USE"] == "1" { return true }
        return !BrowserLaunchEnvironment.current.requiresIsolation && UserDefaults.standard.bool(forKey: enabledKey)
    }

    // MARK: - Variables

    private let queue = DispatchSerialQueue(label: "app.ohm.computer-use", qos: .userInitiated)
    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    private var refs: [String: Ref] = [:]
    /// Never starts over, so an old ref can't come to mean another control.
    private var lastRef = 0

    // MARK: - Initializers

    private init() {
        // For every element: an app that hangs holds an action up briefly.
        AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 2)
    }

    // MARK: - Actions

    /// Runs `action` with arguments `BrowserComputerAction` validated, and
    /// answers JSON.
    func execute(action name: String, arguments: [String: JSONValue]) async throws -> String {
        guard let action = BrowserComputerAction(rawValue: name) else {
            throw BrowserBridgeError.unsupportedAction("computer(\(name))")
        }
        switch action {
        case .apps:
            return try Self.json(
                NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }.map(App.init))
        case .open:
            return try await open(arguments)
        case .windows:
            return try listWindows(arguments)
        case .tree:
            return try readTree(arguments)
        case .click:
            return try click(arguments)
        case .type:
            return try type(arguments)
        case .key:
            let stroke = try await Self.stroke(arguments)
            return try press(stroke, arguments)
        case .screenshot:
            return try await screenshot(arguments)
        }
    }

    // MARK: - Actions - Apps

    /// The running app the arguments name, by every name they give.
    private func resolve(_ arguments: Arguments, changes: Bool = false) throws -> NSRunningApplication {
        let bundleID = arguments["bundleId"]?.stringValue
        let name = arguments["app"]?.stringValue
        let pid = arguments["pid"]?.intValue
        let named = NSWorkspace.shared.runningApplications.filter { app in
            app.activationPolicy != .prohibited && !app.isTerminated
                && bundleID.map { app.bundleIdentifier?.caseInsensitiveCompare($0) == .orderedSame } ?? true
                && name.map { Self.matches($0, bundleID: app.bundleIdentifier, names: Self.names(of: app)) } ?? true
        }
        let shown = name ?? bundleID ?? "The app"
        guard !named.isEmpty else {
            throw BrowserBridgeError.scriptError("\(shown) is not running. Use computer open first.")
        }
        let found = named.filter { app in pid.map { Int(app.processIdentifier) == $0 } ?? true }
        guard let app = found.first(where: { $0.activationPolicy == .regular }) ?? found.first else {
            throw BrowserBridgeError.scriptError("pid \(pid ?? 0) does not belong to \(shown).")
        }
        try Self.allow(
            bundleID: app.bundleIdentifier, names: Self.names(of: app), pid: app.processIdentifier,
            arguments: arguments, changes: changes)
        return app
    }

    /// Throws unless agents may use the app these names resolved to.
    private static func allow(
        bundleID: String?, names: [String], pid: pid_t? = nil, arguments: Arguments, changes: Bool
    ) throws {
        let protections = names.map { BrowserComputerAppProtection(bundleID: bundleID, appName: $0) }
        guard !protections.contains(.refused), pid != getpid() else {
            throw BrowserBridgeError.unsupportedAction(
                "Computer use never reaches Ohm itself, password managers or system security prompts.")
        }
        // The dispatcher asked by the name the agent gave. One that hid what the app is skipped that question.
        let asked = BrowserComputerAppProtection(
            bundleID: arguments["bundleId"]?.stringValue, appName: arguments["app"]?.stringValue)
        guard !changes || !protections.contains(.alwaysAsk) || asked == .alwaysAsk else {
            throw BrowserBridgeError.unsupportedAction(
                "That app always needs the user to approve. Name it by bundleId \(bundleID ?? "").")
        }
    }

    private static func names(of app: NSRunningApplication) -> [String] {
        [app.localizedName, app.bundleURL?.deletingPathExtension().lastPathComponent].compactMap { $0 }
            + (app.localizedName == nil && app.bundleURL == nil ? [""] : [])
    }

    /// Whether `given`, a name, path or bundle ID, is the app with `names`.
    private static func matches(_ given: String, bundleID: String?, names: [String]) -> Bool {
        let given = given.lowercased()
        if given == bundleID?.lowercased() { return true }
        return names.contains { $0.lowercased() == fileName(given) }
    }

    /// `name` without its folders and `.app`.
    private static func fileName(_ name: String) -> String {
        let last = name.split(separator: "/").last.map(String.init) ?? name
        return last.lowercased().hasSuffix(".app") ? String(last.dropLast(4)) : last
    }

    private func open(_ arguments: Arguments) async throws -> String {
        let name = arguments["app"]?.stringValue
        let bundleID = arguments["bundleId"]?.stringValue
        guard let url = Self.installedApp(name: name, bundleID: bundleID) else {
            throw BrowserBridgeError.scriptError("No app named \(name ?? bundleID ?? "") is installed.")
        }
        let bundle = Bundle(url: url)
        let names =
            [url.deletingPathExtension().lastPathComponent]
            + ["CFBundleDisplayName", "CFBundleName"].compactMap { bundle?.object(forInfoDictionaryKey: $0) as? String }
        guard name.map({ Self.matches($0, bundleID: bundle?.bundleIdentifier, names: names) }) ?? true else {
            throw BrowserBridgeError.scriptError("\(bundleID ?? "") is not \(name ?? "").")
        }
        try Self.allow(bundleID: bundle?.bundleIdentifier, names: names, arguments: arguments, changes: true)
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        do {
            return try Self.json(
                App(await NSWorkspace.shared.openApplication(at: url, configuration: configuration)))
        } catch {
            throw BrowserBridgeError.scriptError("\(names[0]) did not open: \(error.localizedDescription)")
        }
    }

    private static func installedApp(name: String?, bundleID: String?) -> URL? {
        let workspace = NSWorkspace.shared
        if let bundleID { return workspace.urlForApplication(withBundleIdentifier: bundleID) }
        guard let name else { return nil }
        let running = workspace.runningApplications.first {
            $0.activationPolicy == .regular && matches(name, bundleID: $0.bundleIdentifier, names: names(of: $0))
        }
        if let url = running?.bundleURL ?? workspace.urlForApplication(withBundleIdentifier: name) { return url }
        let folders = [
            "/Applications", "/Applications/Utilities", "/System/Applications", "/System/Applications/Utilities",
            NSHomeDirectory() + "/Applications",
        ]
        return folders.map { URL(filePath: $0).appending(path: fileName(name) + ".app") }
            .first { FileManager.default.fileExists(atPath: $0.path) }
    }

    /// Brings `app` to the front and waits until macOS says it is there.
    private func bringForward(_ app: NSRunningApplication, raising window: AXUIElement? = nil) throws {
        if let window { AXUIElementPerformAction(window, kAXRaiseAction as CFString) }
        let deadline = ContinuousClock.now + .seconds(1.5)
        if !Self.isFrontmost(app) {
            app.activate()
            AXUIElementSetAttributeValue(
                AXUIElementCreateApplication(app.processIdentifier), kAXFrontmostAttribute as CFString, kCFBooleanTrue)
        }
        while !Self.isFrontmost(app), ContinuousClock.now < deadline { Thread.sleep(forTimeInterval: 0.02) }
        guard Self.isFrontmost(app) else {
            throw BrowserBridgeError.scriptError(
                "\(app.localizedName ?? "The app") did not come to the front, so nothing was sent.")
        }
    }

    private static func isFrontmost(_ app: NSRunningApplication) -> Bool {
        NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier
    }

    // MARK: - Actions - Windows

    private func listWindows(_ arguments: Arguments) throws -> String {
        let target = arguments["app"] == nil && arguments["bundleId"] == nil ? nil : try resolve(arguments)
        let pid = target.map { Int($0.processIdentifier) } ?? arguments["pid"]?.intValue
        var apps: [pid_t: NSRunningApplication] = [:]
        for app in NSWorkspace.shared.runningApplications { apps[app.processIdentifier] = app }
        let reports = Self.windowsOnScreen().compactMap { window -> WindowReport? in
            guard window.layer == 0, pid.map({ Int(window.pid) == $0 }) ?? true, let app = apps[window.pid],
                // What a password manager or a private Ohm window is titled stays with the person.
                (try? Self.allow(
                    bundleID: app.bundleIdentifier, names: Self.names(of: app), pid: window.pid, arguments: arguments,
                    changes: false)) != nil
            else { return nil }
            return WindowReport(
                windowId: window.id, app: app.localizedName ?? "", bundleId: app.bundleIdentifier, pid: window.pid,
                title: window.title, bounds: Bounds(window.bounds))
        }
        return try Self.json(reports)
    }

    /// Every visible window, frontmost first.
    private static func windowsOnScreen() -> [Window] {
        let listed = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
        return (listed as? [[String: Any]] ?? []).compactMap { info in
            guard let id = info[kCGWindowNumber as String] as? CGWindowID,
                let pid = info[kCGWindowOwnerPID as String] as? pid_t,
                let box = info[kCGWindowBounds as String] as? NSDictionary,
                let bounds = CGRect(dictionaryRepresentation: box),
                (info[kCGWindowAlpha as String] as? Double ?? 1) > 0
            else { return nil }
            return Window(
                id: id, pid: pid, layer: info[kCGWindowLayer as String] as? Int ?? 0, bounds: bounds,
                title: info[kCGWindowName as String] as? String)
        }
    }

    /// The window `windowId` names, or nil when the arguments give none.
    private func window(_ arguments: Arguments, of app: NSRunningApplication) throws -> Window? {
        guard let id = arguments["windowId"]?.intValue else { return nil }
        let found = Self.windowsOnScreen().first { Int($0.id) == id && $0.pid == app.processIdentifier }
        guard let found else {
            throw BrowserBridgeError.scriptError(
                "windowId \(id) is not a window \(app.localizedName ?? "the app") shows now. Use computer windows.")
        }
        return found
    }

    /// The accessibility element of `window`. Accessibility gives no window
    /// IDs, so it is the one with the same frame, and title where known.
    private func element(of window: Window, in app: NSRunningApplication) throws -> AXUIElement {
        let root = AXUIElementCreateApplication(app.processIdentifier)
        let sameFrame = Self.elements(root, kAXWindowsAttribute).filter { element in
            guard let frame = Self.frame(element) else { return false }
            return abs(frame.minX - window.bounds.minX) < 2 && abs(frame.minY - window.bounds.minY) < 2
                && abs(frame.width - window.bounds.width) < 2 && abs(frame.height - window.bounds.height) < 2
        }
        let titled = sameFrame.first { Self.string($0, kAXTitleAttribute) == window.title }
        guard let element = titled ?? sameFrame.first else {
            throw BrowserBridgeError.scriptError("windowId \(window.id) does not offer its controls.")
        }
        return element
    }

    // MARK: - Actions - Tree

    private func readTree(_ arguments: Arguments) throws -> String {
        try Self.requireAccessibility()
        let app = try resolve(arguments)
        let pid = app.processIdentifier
        let root = AXUIElementCreateApplication(pid)
        // Electron apps build their tree only once asked.
        AXUIElementSetAttributeValue(root, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        var walk = Walk(
            maxDepth: arguments["depth"]?.intValue ?? 12, maxNodes: arguments["maxNodes"]?.intValue ?? 400)
        purgeRefs()
        if let window = try window(arguments, of: app) {
            visit(try element(of: window, in: app), depth: 0, level: 0, pid: pid, walk: &walk)
        } else {
            let children = Self.elements(root, kAXChildrenAttribute)
            guard !children.isEmpty else {
                throw BrowserBridgeError.scriptError("\(app.localizedName ?? "The app") offers no controls to read.")
            }
            // Windows matter most, so the menu bar comes after them.
            let isMenuBar = children.map { Self.string($0, kAXRoleAttribute) == kAXMenuBarRole }
            for wanted in [false, true] {
                for (child, menuBar) in zip(children, isMenuBar) where menuBar == wanted {
                    visit(child, depth: 0, level: 0, pid: pid, walk: &walk)
                }
            }
        }
        return try Self.json(
            TreeReport(
                app: app.localizedName ?? "", pid: pid, nodes: walk.nodes, truncated: walk.truncated,
                refsExpireInSeconds: Int(Self.refLifetime.components.seconds)))
    }

    /// Adds `element` and what it holds to `walk`. A group that says nothing
    /// of itself is passed through: `level` counts it, `depth` doesn't.
    private func visit(_ element: AXUIElement, depth: Int, level: Int, pid: pid_t, walk: inout Walk) {
        guard depth < walk.maxDepth, level < 80, walk.nodes.count < walk.maxNodes, walk.visited < walk.maxNodes * 5,
            ContinuousClock.now < walk.deadline, !Task.isCancelled
        else {
            walk.truncated = true
            return
        }
        walk.visited += 1
        let names = [
            kAXRoleAttribute, kAXSubroleAttribute, kAXTitleAttribute, kAXDescriptionAttribute, kAXEnabledAttribute,
            kAXFocusedAttribute, kAXSelectedAttribute, kAXChildrenAttribute,
        ]
        var copied: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(element, names as CFArray, [], &copied) == .success,
            let values = copied as? [AnyObject], values.count == names.count, let role = values[0] as? String
        else { return }
        let secure = role == Self.secureField || values[1] as? String == Self.secureField
        // A window's close button says only by its subrole what it is.
        let name = [values[2], values[3], role == kAXButtonRole ? values[1] : nil].lazy.compactMap { $0 as? String }
            .first { !$0.isEmpty }
        // A password field's value is never asked for, not just left out.
        let value = secure ? nil : Self.text(element, kAXValueAttribute)
        let isSilentGroup = [kAXGroupRole, kAXUnknownRole].contains(role) && name == nil && value == nil
        if !isSilentGroup {
            lastRef += 1
            let ref = "c\(lastRef)"
            refs[ref] = Ref(element: element, pid: pid, expires: .now + Self.refLifetime)
            walk.nodes.append(
                Node(
                    ref: ref, depth: depth, role: role, name: name.map { String($0.prefix(200)) },
                    value: value.map { String($0.prefix(300)) }, enabled: values[4] as? Bool == false ? false : nil,
                    focused: values[5] as? Bool == true ? true : nil, secure: secure ? true : nil,
                    bounds: Self.frame(element).map(Bounds.init)))
        }
        // A closed menu holds hundreds of items nobody sees.
        if role == kAXMenuBarItemRole, values[6] as? Bool != true { return }
        for child in values[7] as? [AXUIElement] ?? [] {
            visit(child, depth: isSilentGroup ? depth : depth + 1, level: level + 1, pid: pid, walk: &walk)
        }
    }

    private func purgeRefs() {
        refs = refs.filter { $0.value.expires > .now }
    }

    /// The element `ref` names in `app`, or nil when the arguments give none.
    private func element(_ arguments: Arguments, in app: NSRunningApplication) throws -> AXUIElement? {
        guard let ref = arguments["ref"]?.stringValue else { return nil }
        purgeRefs()
        guard let kept = refs[ref] else {
            throw BrowserBridgeError.scriptError("Ref \(ref) is unknown or expired. Read the tree again for new refs.")
        }
        guard kept.pid == app.processIdentifier else {
            throw BrowserBridgeError.scriptError("Ref \(ref) belongs to another app.")
        }
        guard Self.string(kept.element, kAXRoleAttribute) != nil else {
            refs[ref] = nil
            throw BrowserBridgeError.scriptError("Ref \(ref) is no longer on screen. Read the tree again for new refs.")
        }
        return kept.element
    }

    // MARK: - Actions - Click

    private func click(_ arguments: Arguments) throws -> String {
        try Self.requireAccessibility()
        let app = try resolve(arguments, changes: true)
        let window = try window(arguments, of: app)
        if let element = try element(arguments, in: app) {
            if Self.press(element) { return try report(app, method: "AXPress") }
            try click(element, in: app)
            return try report(app, method: "click")
        }
        guard let x = arguments["x"]?.doubleValue, let y = arguments["y"]?.doubleValue else {
            throw BrowserBridgeError.scriptError("A click needs a ref, or x and y.")
        }
        let point = CGPoint(x: x, y: y)
        let windowElement = try window.map { try element(of: $0, in: app) }
        if let windowElement { AXUIElementPerformAction(windowElement, kAXRaiseAction as CFString) }
        let under = Self.windowsOnScreen().first { $0.pid == app.processIdentifier && $0.bounds.contains(point) }
        guard let under, window == nil || under.id == window?.id else {
            let place = "\(window == nil ? "a window" : "that window") of \(app.localizedName ?? "the app")"
            throw BrowserBridgeError.scriptError("\(Int(x)), \(Int(y)) is not inside \(place).")
        }
        var hit: AXUIElement?
        let root = AXUIElementCreateApplication(app.processIdentifier)
        if AXUIElementCopyElementAtPosition(root, Float(x), Float(y), &hit) == .success, let hit, Self.press(hit) {
            return try report(app, method: "AXPress")
        }
        try bringForward(app, raising: windowElement)
        try sendClick(at: point, to: app)
        return try report(app, method: "click")
    }

    /// Presses `element` when it offers that. One that opens a dialog answers
    /// only once the dialog closes, so running out of time is a press too:
    /// clicking as well would press twice.
    private static func press(_ element: AXUIElement) -> Bool {
        var actions: CFArray?
        guard AXUIElementCopyActionNames(element, &actions) == .success,
            (actions as? [String])?.contains(kAXPressAction) == true
        else { return false }
        let result = AXUIElementPerformAction(element, kAXPressAction as CFString)
        return result == .success || result == .cannotComplete
    }

    private func click(_ element: AXUIElement, in app: NSRunningApplication) throws {
        let window: AXUIElement? = Self.attribute(element, kAXWindowAttribute).flatMap(Self.asElement)
        try bringForward(app, raising: window)
        guard let frame = Self.frame(element), !frame.isEmpty else {
            throw BrowserBridgeError.scriptError("That control has no place on screen to click.")
        }
        try sendClick(at: CGPoint(x: frame.midX, y: frame.midY), to: app)
    }

    private func sendClick(at point: CGPoint, to app: NSRunningApplication) throws {
        guard Self.isFrontmost(app), Self.lies(app, under: point) else {
            throw BrowserBridgeError.scriptError(
                "Something else covers that point of \(app.localizedName ?? "the app"), so nothing was clicked.")
        }
        let source = CGEventSource(stateID: .privateState)
        for type in [CGEventType.mouseMoved, .leftMouseDown, .leftMouseUp] {
            let event = CGEvent(
                mouseEventSource: source, mouseType: type, mouseCursorPosition: point, mouseButton: .left)
            event?.flags = []
            if type != .mouseMoved { event?.setIntegerValueField(.mouseEventClickState, value: 1) }
            event?.post(tap: .cghidEventTap)
            Thread.sleep(forTimeInterval: 0.02)
        }
    }

    /// Whether a click at `point` reaches `app`, as Accessibility answers what
    /// is there. Safari's pages belong to a WebKit process, and some apps
    /// answer nothing; then the app must own the top window there.
    private static func lies(_ app: NSRunningApplication, under point: CGPoint) -> Bool {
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
        let top = windowsOnScreen().first {
            $0.bounds.contains(point) && !passed.contains($0.pid)
                && ($0.pid == app.processIdentifier || NSRunningApplication(processIdentifier: $0.pid) != nil)
        }
        return top?.pid == app.processIdentifier
    }

    // MARK: - Actions - Keyboard

    private struct Stroke: Sendable {
        let keyCode: CGKeyCode
        let flags: CGEventFlags
    }

    private func type(_ arguments: Arguments) throws -> String {
        let text = arguments["text"]?.stringValue ?? ""
        let app = try focus(arguments)
        var chunk: [UInt16] = []
        func flush() throws {
            guard !chunk.isEmpty else { return }
            try send(keyCode: 0, text: chunk, to: app)
            chunk.removeAll()
        }
        for character in text {
            let key = character.isNewline ? kVK_Return : character == "\t" ? kVK_Tab : nil
            if let key {
                try flush()
                try send(keyCode: CGKeyCode(key), to: app)
                // Return and Tab may move the focus, which the next chunk checks.
                Thread.sleep(forTimeInterval: 0.05)
            } else {
                // An event carries at most 20 UTF-16 units.
                if chunk.count + character.utf16.count > 20 { try flush() }
                chunk.append(contentsOf: character.utf16)
            }
        }
        try flush()
        return try report(app, detail: "Typed \(text.count) characters.")
    }

    private func press(_ stroke: Stroke, _ arguments: Arguments) throws -> String {
        let app = try focus(arguments)
        try send(keyCode: stroke.keyCode, flags: stroke.flags, to: app)
        return try report(app)
    }

    /// Brings the app, and the window or control the arguments name, to the
    /// front for the keyboard.
    private func focus(_ arguments: Arguments) throws -> NSRunningApplication {
        try Self.requireAccessibility()
        let app = try resolve(arguments, changes: true)
        let window = try window(arguments, of: app).map { try element(of: $0, in: app) }
        let element = try element(arguments, in: app)
        if let element, Self.isSecure(element) { throw Self.secureFieldError }
        try bringForward(app, raising: window)
        if let element {
            if AXUIElementSetAttributeValue(element, kAXFocusedAttribute as CFString, kCFBooleanTrue) != .success {
                try click(element, in: app)
            }
            Thread.sleep(forTimeInterval: 0.05)
        }
        return app
    }

    /// Sends one key, or `text` in its place, to `app` alone, once it is sure
    /// the app has the keyboard and no password field does.
    private func send(
        keyCode: CGKeyCode, flags: CGEventFlags = [], text: [UInt16] = [], to app: NSRunningApplication
    ) throws {
        try Task.checkCancellation()
        guard Self.isFrontmost(app) else {
            throw BrowserBridgeError.scriptError(
                "\(app.localizedName ?? "The app") lost the keyboard, so Ohm stopped typing.")
        }
        let focused = Self.attribute(AXUIElementCreateApplication(app.processIdentifier), kAXFocusedUIElementAttribute)
            .flatMap(Self.asElement)
        guard !IsSecureEventInputEnabled(), focused.map(Self.isSecure) != true else { throw Self.secureFieldError }
        let source = CGEventSource(stateID: .privateState)
        for isDown in [true, false] {
            guard let event = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: isDown) else {
                throw BrowserBridgeError.scriptError("macOS refused the key.")
            }
            // Arrow and function keys arrive with flags of their own, which stay.
            event.flags = event.flags.intersection([.maskNumericPad, .maskSecondaryFn]).union(flags)
            if !text.isEmpty { event.keyboardSetUnicodeString(stringLength: text.count, unicodeString: text) }
            event.postToPid(app.processIdentifier)
        }
        Thread.sleep(forTimeInterval: 0.01)
    }

    private static var secureFieldError: BrowserBridgeError {
        .unsupportedAction("A password field has the keyboard. Computer use never types there; ask the user to.")
    }

    private static func isSecure(_ element: AXUIElement) -> Bool {
        [kAXSubroleAttribute, kAXRoleAttribute].contains { string(element, $0) == secureField }
    }

    /// The key the arguments name on the person's keyboard layout, which
    /// macOS answers only on the main thread.
    @MainActor
    private static func stroke(_ arguments: [String: JSONValue]) throws -> Stroke {
        let name = arguments["key"]?.stringValue ?? ""
        var flags: CGEventFlags = []
        for modifier in arguments["modifiers"]?.arrayValue ?? [] {
            flags.formUnion(modifier.stringValue.flatMap { modifierFlags[$0] } ?? [])
        }
        if let code = keyCodes[name.lowercased()] { return Stroke(keyCode: CGKeyCode(code), flags: flags) }
        let isShortcut = !flags.isDisjoint(with: [.maskCommand, .maskControl])
        let wanted = isShortcut ? name.lowercased() : name
        if name.count == 1, let source = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
            let property = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData)
        {
            let layout = Unmanaged<CFData>.fromOpaque(property).takeUnretainedValue() as Data
            for shift in [false, true] {
                for code in UInt16(0)..<128 where character(of: code, shift: shift, layout: layout) == wanted {
                    return Stroke(keyCode: code, flags: shift ? flags.union(.maskShift) : flags)
                }
            }
        }
        throw BrowserBridgeError.scriptError("The keyboard has no key named \(name).")
    }

    private static func character(of code: UInt16, shift: Bool, layout: Data) -> String? {
        var dead: UInt32 = 0
        var length = 0
        var characters = [UniChar](repeating: 0, count: 4)
        let status = layout.withUnsafeBytes { bytes -> OSStatus in
            guard let keyboard = bytes.baseAddress?.assumingMemoryBound(to: UCKeyboardLayout.self) else { return -1 }
            return UCKeyTranslate(
                keyboard, code, UInt16(kUCKeyActionDown), shift ? UInt32(shiftKey >> 8) : 0, UInt32(LMGetKbdType()),
                OptionBits(kUCKeyTranslateNoDeadKeysMask), &dead, characters.count, &length, &characters)
        }
        guard status == noErr, length > 0 else { return nil }
        return String(utf16CodeUnits: characters, count: length)
    }

    // MARK: - Actions - Screenshot

    private func screenshot(_ arguments: Arguments) async throws -> String {
        guard CGPreflightScreenCaptureAccess() else {
            throw BrowserBridgeError.scriptError(
                "Ohm needs Screen Recording access for screenshots. Ask the user to allow Ohm in System Settings, Privacy & Security, Screen & System Audio Recording, then reopen Ohm."
            )
        }
        let app = try resolve(arguments)
        let front = Self.windowsOnScreen().first {
            $0.pid == app.processIdentifier && $0.layer == 0 && $0.bounds.width > 40 && $0.bounds.height > 40
        }
        guard let window = try window(arguments, of: app) ?? front else {
            throw BrowserBridgeError.scriptError("\(app.localizedName ?? "The app") shows no window to capture.")
        }
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
            let shared = content.windows.first {
                $0.windowID == window.id && $0.owningApplication?.processID == app.processIdentifier
            }
            guard let shared else { throw BrowserBridgeError.scriptError("That window is no longer on screen.") }
            let filter = SCContentFilter(desktopIndependentWindow: shared)
            let size = filter.contentRect.size
            let scale = min(
                CGFloat(filter.pointPixelScale), Self.maximumImageSide / max(size.width, size.height, 1))
            let configuration = SCStreamConfiguration()
            configuration.width = max(1, Int(size.width * scale))
            configuration.height = max(1, Int(size.height * scale))
            configuration.showsCursor = false
            configuration.ignoreShadowsSingleWindow = true
            let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
            guard let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
                throw BrowserBridgeError.scriptError("The capture could not be saved as a PNG.")
            }
            return try Self.json(
                ScreenshotReport(
                    base64PNG: png.base64EncodedString(), width: image.width, height: image.height,
                    windowId: window.id, bounds: Bounds(shared.frame), pixelsPerPoint: Double(scale)))
        } catch let error as BrowserBridgeError {
            throw error
        } catch {
            throw BrowserBridgeError.scriptError("The window could not be captured: \(error.localizedDescription)")
        }
    }

    // MARK: - Actions - Accessibility

    private static func requireAccessibility() throws {
        guard AXIsProcessTrusted() else {
            throw BrowserBridgeError.scriptError(
                "Ohm needs Accessibility access to use other apps. Ask the user to allow Ohm in System Settings, Privacy & Security, Accessibility."
            )
        }
    }

    private static func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
    }

    private static func asElement(_ value: CFTypeRef) -> AXUIElement? {
        CFGetTypeID(value) == AXUIElementGetTypeID() ? (value as! AXUIElement) : nil
    }

    private static func elements(_ element: AXUIElement, _ name: String) -> [AXUIElement] {
        attribute(element, name) as? [AXUIElement] ?? []
    }

    private static func string(_ element: AXUIElement, _ name: String) -> String? {
        attribute(element, name) as? String
    }

    /// A value as a person reads it: text, or a number such as a checkbox's.
    private static func text(_ element: AXUIElement, _ name: String) -> String? {
        let value = attribute(element, name)
        let text = value as? String ?? (value as? NSNumber)?.stringValue
        return text?.isEmpty == false ? text : nil
    }

    private static func frame(_ element: AXUIElement) -> CGRect? {
        var origin = CGPoint.zero
        var size = CGSize.zero
        guard let position = attribute(element, kAXPositionAttribute), CFGetTypeID(position) == AXValueGetTypeID(),
            let extent = attribute(element, kAXSizeAttribute), CFGetTypeID(extent) == AXValueGetTypeID(),
            AXValueGetValue(position as! AXValue, .cgPoint, &origin),
            AXValueGetValue(extent as! AXValue, .cgSize, &size)
        else { return nil }
        return CGRect(origin: origin, size: size)
    }

    // MARK: - Actions - Answers

    private func report(_ app: NSRunningApplication, method: String? = nil, detail: String? = nil) throws -> String {
        try Self.json(
            ActionReport(app: app.localizedName ?? "", pid: app.processIdentifier, method: method, detail: detail))
    }

    private static func json(_ value: some Encodable) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try encoder.encode(value), as: UTF8.self)
    }
}
