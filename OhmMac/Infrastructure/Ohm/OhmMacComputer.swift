import AppKit
import ApplicationServices
import Carbon.HIToolbox
import OhmAgentRuntime
@preconcurrency import ScreenCaptureKit

/// Runs the `computer` tool on this Mac's other apps through public macOS
/// APIs: a `ComputerHand` for each app reads and works its controls, and
/// ScreenCaptureKit captures one window.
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
/// of its own, one action at a time, and never on the main thread. Nothing
/// runs between actions, and what they leave behind goes after a while.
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

    private struct WindowReport: Encodable {
        let windowId: CGWindowID
        let app: String
        let bundleId: String?
        let pid: pid_t
        let title: String?
        let bounds: ComputerBounds
    }

    private struct ScreenshotReport: Encodable {
        let base64PNG: String
        let width: Int
        let height: Int
        let windowId: CGWindowID
        let bounds: ComputerBounds
        /// Image pixels for each point of `bounds`.
        let pixelsPerPoint: Double
    }

    /// The hand that works one app, kept for as long as its refs are good.
    private struct Kept {
        let hand: ComputerHand<OhmMacComputerScreen>
        var lastUse: ContinuousClock.Instant
    }

    private typealias Arguments = [String: JSONValue]

    // MARK: - Static Variables

    static let shared = OhmMacComputer()

    /// Where Settings keeps whether Ask may use other apps, on until the person
    /// turns it off, because it asks for each app.
    static let askEnabledKey = "ohm.ask.computerUseEnabled"
    /// Where Settings keeps whether agents outside Ohm may, off until the
    /// person turns it on.
    static let commandLineEnabledKey = "ohm.cli.computerUseEnabled"

    /// How long an app's refs stay good after its last action.
    private static let refLifetime: Duration = .seconds(300)
    private static let maximumImageSide: CGFloat = 2_400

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

    /// Whether Ask may use other apps now.
    static var isEnabled: Bool { isTurnedOn(askEnabledKey, otherwise: true) }

    /// Whether agents outside Ohm may.
    static var isEnabledForCommandLine: Bool { isTurnedOn(commandLineEnabledKey, otherwise: false) }

    /// An isolated launch shares the installed app's preferences, so there only
    /// the launch itself says so.
    private static func isTurnedOn(_ key: String, otherwise unset: Bool) -> Bool {
        if ProcessInfo.processInfo.environment["OHM_ENABLE_COMPUTER_USE"] == "1" { return true }
        return !BrowserLaunchEnvironment.current.requiresIsolation
            && UserDefaults.standard.object(forKey: key) as? Bool ?? unset
    }

    // MARK: - Variables

    private let queue = DispatchSerialQueue(label: "app.ohm.computer-use", qos: .userInitiated)
    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    private var hands: [pid_t: Kept] = [:]
    /// Never starts over, so an old ref can't come to mean another control.
    private var lastRef = 0
    private var tidying: Task<Void, Never>?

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
        case .steps:
            // The dispatcher runs each step as an action of its own.
            throw BrowserBridgeError.unsupportedAction("computer(\(name))")
        }
    }

    /// The hand for `app`, with the refs it gave out before.
    private func hand(for app: NSRunningApplication) -> ComputerHand<OhmMacComputerScreen> {
        let pid = app.processIdentifier
        let hand =
            hands[pid]?.hand
            ?? ComputerHand(screen: OhmMacComputerScreen(app), name: app.localizedName ?? "", pid: pid) {
                [unowned self] in assumeIsolated { $0.newRef() }
            }
        hands[pid] = Kept(hand: hand, lastUse: .now)
        tidyLater()
        return hand
    }

    private func newRef() -> String {
        lastRef += 1
        return "c\(lastRef)"
    }

    /// Lets go of each app a while after its last action, and ends the extra work it was asked for.
    private func tidyLater() {
        tidying?.cancel()
        tidying = Task { [weak self] in
            guard (try? await Task.sleep(for: Self.refLifetime)) != nil else { return }
            await self?.tidy()
        }
    }

    private func tidy() {
        for (pid, kept) in hands where kept.lastUse + Self.refLifetime <= .now {
            if kept.hand.isDescribedFully { kept.hand.screen.describeBriefly() }
            hands[pid] = nil
        }
        if !hands.isEmpty { tidyLater() }
    }

    // MARK: - Actions - Target

    /// The app the arguments name, as it is now, and what `action` would press
    /// there. Throws for an app agents never use.
    func target(of action: BrowserComputerAction, arguments: [String: JSONValue]) throws -> ComputerTarget {
        if action == .open { return try installed(arguments).target }
        let app = try resolve(arguments)
        let target = Self.target(bundleID: app.bundleIdentifier, names: Self.names(of: app))
        guard action != .windows else { return target }
        let missing: ComputerPermission? =
            action == .screenshot
            ? CGPreflightScreenCaptureAccess() ? nil : .screenRecording : AXIsProcessTrusted() ? nil : .accessibility
        let (presses, pays) = missing == nil ? weigh(action, arguments, in: app) : ([], false)
        return ComputerTarget(
            app: target.app, protection: target.protection, missing: missing, presses: presses, pays: pays)
    }

    private static func target(bundleID: String?, names: [String]) -> ComputerTarget {
        let protections = names.map { BrowserComputerAppProtection(bundleID: bundleID, appName: $0) }
        return ComputerTarget(
            app: ComputerApp(name: names.first ?? "", bundleID: bundleID ?? names.first ?? ""),
            protection: protections.contains(.refused)
                ? .refused : protections.contains(.alwaysAsk) ? .alwaysAsk : .standard)
    }

    /// The names of the controls `action` presses, and whether that pays.
    private func weigh(
        _ action: BrowserComputerAction, _ arguments: Arguments, in app: NSRunningApplication
    ) -> (names: [String], pays: Bool) {
        let hand = hand(for: app)
        switch action {
        case .click:
            if let ref = arguments["ref"]?.stringValue {
                // One that is gone fails as the click it is.
                return (try? hand.element(ref)).map { hand.weigh(clicking: $0) } ?? ([], false)
            }
            guard let x = arguments["x"]?.doubleValue, let y = arguments["y"]?.doubleValue else { return ([], false) }
            return hand.weigh(clicking: hand.screen.element(at: CGPoint(x: x, y: y)))
        case .key:
            let key = arguments["key"]?.stringValue?.lowercased() ?? ""
            return ["return", "enter", "space", " "].contains(key) ? hand.weighKey() : ([], false)
        case .type:
            let presses = arguments["text"]?.stringValue?.contains(where: \.isNewline) == true
            return presses ? hand.weighKey() : ([], false)
        case .apps, .windows, .tree, .open, .screenshot, .steps:
            return ([], false)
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
        let (url, target) = try installed(arguments)
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = arguments["front"]?.boolValue ?? false
        do {
            return try Self.json(
                App(await NSWorkspace.shared.openApplication(at: url, configuration: configuration)))
        } catch {
            throw BrowserBridgeError.scriptError("\(target.app.name) did not open: \(error.localizedDescription)")
        }
    }

    /// The installed app the arguments name, running or not.
    private func installed(_ arguments: Arguments) throws -> (url: URL, target: ComputerTarget) {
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
        return (url, Self.target(bundleID: bundle?.bundleIdentifier, names: names))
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

    // MARK: - Actions - Windows

    private func listWindows(_ arguments: Arguments) throws -> String {
        let target = arguments["app"] == nil && arguments["bundleId"] == nil ? nil : try resolve(arguments)
        let pid = target.map { Int($0.processIdentifier) } ?? arguments["pid"]?.intValue
        var apps: [pid_t: NSRunningApplication] = [:]
        for app in NSWorkspace.shared.runningApplications { apps[app.processIdentifier] = app }
        let reports = OhmMacComputerWindow.onScreen().compactMap { window -> WindowReport? in
            guard window.layer == 0, pid.map({ Int(window.pid) == $0 }) ?? true, let app = apps[window.pid],
                // What a password manager or a private Ohm window is titled stays with the person.
                (try? Self.allow(
                    bundleID: app.bundleIdentifier, names: Self.names(of: app), pid: window.pid, arguments: arguments,
                    changes: false)) != nil
            else { return nil }
            return WindowReport(
                windowId: window.id, app: app.localizedName ?? "", bundleId: app.bundleIdentifier, pid: window.pid,
                title: window.title, bounds: ComputerBounds(window.bounds))
        }
        return try Self.json(reports)
    }

    /// The window `windowId` names, or nil when the arguments give none.
    private func window(_ arguments: Arguments, of app: NSRunningApplication) throws -> OhmMacComputerWindow? {
        guard let id = arguments["windowId"]?.intValue else { return nil }
        let found = OhmMacComputerWindow.onScreen().first { Int($0.id) == id && $0.pid == app.processIdentifier }
        guard let found else {
            throw BrowserBridgeError.scriptError(
                "windowId \(id) is not a window \(app.localizedName ?? "the app") shows now. Use computer windows.")
        }
        return found
    }

    // MARK: - Actions - Controls

    private func readTree(_ arguments: Arguments) throws -> String {
        try Self.requireAccessibility()
        let app = try resolve(arguments)
        let hand = hand(for: app)
        return try Self.json(
            hand.read(
                window: try window(arguments, of: app).map { try element(of: $0, in: hand) },
                maxDepth: arguments["depth"]?.intValue ?? 12, maxNodes: arguments["maxNodes"]?.intValue ?? 400,
                refsExpireInSeconds: Int(Self.refLifetime.components.seconds)))
    }

    private func click(_ arguments: Arguments) throws -> String {
        try Self.requireAccessibility()
        let app = try resolve(arguments, changes: true)
        let hand = hand(for: app)
        if let ref = arguments["ref"]?.stringValue { return try Self.json(hand.click(hand.element(ref))) }
        guard let x = arguments["x"]?.doubleValue, let y = arguments["y"]?.doubleValue else {
            throw BrowserBridgeError.scriptError("A click needs a ref, or x and y.")
        }
        let point = CGPoint(x: x, y: y)
        let window = try window(arguments, of: app)
        let under = OhmMacComputerWindow.onScreen().first {
            $0.pid == app.processIdentifier && $0.bounds.contains(point) && (window == nil || $0.id == window?.id)
        }
        guard under != nil else {
            let place = "\(window == nil ? "a window" : "that window") of \(app.localizedName ?? "the app")"
            throw BrowserBridgeError.scriptError("\(Int(x)), \(Int(y)) is not inside \(place).")
        }
        return try Self.json(hand.click(at: point))
    }

    private func type(_ arguments: Arguments) throws -> String {
        let (hand, element) = try keyboard(arguments)
        return try Self.json(
            hand.type(
                arguments["text"]?.stringValue ?? "", into: element, inFront: arguments["front"]?.boolValue ?? false))
    }

    private func press(_ stroke: ComputerStroke, _ arguments: Arguments) throws -> String {
        let (hand, element) = try keyboard(arguments)
        return try Self.json(
            hand.press(stroke, on: element, inFront: arguments["front"]?.boolValue ?? false))
    }

    /// The hand and the control, or window, the keyboard is for.
    private func keyboard(
        _ arguments: Arguments
    ) throws -> (ComputerHand<OhmMacComputerScreen>, OhmMacComputerScreen.Element?) {
        try Self.requireAccessibility()
        let app = try resolve(arguments, changes: true)
        let hand = hand(for: app)
        if let ref = arguments["ref"]?.stringValue { return (hand, try hand.element(ref)) }
        if let window = try window(arguments, of: app) { hand.screen.makeMain(try element(of: window, in: hand)) }
        return (hand, nil)
    }

    private func element(
        of window: OhmMacComputerWindow, in hand: ComputerHand<OhmMacComputerScreen>
    ) throws -> OhmMacComputerScreen.Element {
        guard let element = hand.screen.window(filling: window.bounds, title: window.title) else {
            throw BrowserBridgeError.scriptError("windowId \(window.id) does not offer its controls.")
        }
        return element
    }

    // MARK: - Actions - Keyboard

    /// The key the arguments name on the person's keyboard layout, which
    /// macOS answers only on the main thread.
    @MainActor
    private static func stroke(_ arguments: [String: JSONValue]) throws -> ComputerStroke {
        let name = arguments["key"]?.stringValue ?? ""
        var flags: CGEventFlags = []
        for modifier in arguments["modifiers"]?.arrayValue ?? [] {
            flags.formUnion(modifier.stringValue.flatMap { modifierFlags[$0] } ?? [])
        }
        if let code = keyCodes[name.lowercased()] {
            return ComputerStroke(keyCode: UInt16(code), flags: flags.rawValue)
        }
        let isShortcut = !flags.isDisjoint(with: [.maskCommand, .maskControl])
        let wanted = isShortcut ? name.lowercased() : name
        if name.count == 1, let source = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
            let property = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData)
        {
            let layout = Unmanaged<CFData>.fromOpaque(property).takeUnretainedValue() as Data
            for shift in [false, true] {
                for code in UInt16(0)..<128 where character(of: code, shift: shift, layout: layout) == wanted {
                    return ComputerStroke(
                        keyCode: code, flags: (shift ? flags.union(.maskShift) : flags).rawValue,
                        character: isShortcut ? wanted : nil)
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
        let front = OhmMacComputerWindow.onScreen().first {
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
                    windowId: window.id, bounds: ComputerBounds(shared.frame), pixelsPerPoint: Double(scale)))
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

    // MARK: - Actions - Answers

    private static func json(_ value: some Encodable) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try encoder.encode(value), as: UTF8.self)
    }
}
