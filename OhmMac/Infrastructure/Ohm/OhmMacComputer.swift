import AppKit
import ApplicationServices
import Carbon.HIToolbox
import OhmAgentRuntime

/// Runs the `computer` tool on this Mac's other apps through public macOS
/// APIs: a `ComputerHand` for each app reads and works its controls, and
/// `OhmWindowPictures` captures one window.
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
        /// Only given for one that is minimized, hidden or in another desktop Space.
        let isHidden: Bool?
    }

    /// What an action has to say besides that it worked.
    private struct TextReport: Encodable {
        var ok = true
        var text: String?
        var items: [String]?
    }

    private struct ScreenshotReport: Encodable {
        let base64JPEG: String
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

    /// What the person's clipboard held before Ohm copies something out of an app, to put back after.
    private struct HeldClipboard: Sendable {
        private let items: [[NSPasteboard.PasteboardType: Data]]
        private let count: Int

        @MainActor
        init() {
            let clipboard = NSPasteboard.general
            count = clipboard.changeCount
            items = (clipboard.pasteboardItems ?? []).map { item in
                item.types.reduce(into: [:]) { $0[$1] = item.data(forType: $1) }
            }
        }

        /// The text that comes, but never one marked secret, with everything the clipboard held back in place.
        @MainActor
        func takeCopied() async -> String? {
            let clipboard = NSPasteboard.general
            for _ in 0..<20 where clipboard.changeCount == count { try? await Task.sleep(for: .milliseconds(25)) }
            guard clipboard.changeCount != count else { return nil }
            let isSecret = clipboard.types?.contains(.init("org.nspasteboard.ConcealedType")) == true
            let text = isSecret ? nil : clipboard.string(forType: .string)
            clipboard.clearContents()
            clipboard.writeObjects(
                items.map { held in
                    let item = NSPasteboardItem()
                    for (type, data) in held { item.setData(data, forType: type) }
                    return item
                })
            return text
        }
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
    /// Large enough to read a window by, and no larger: `region` shows the rest.
    private static let imageSide: CGFloat = 1_280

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
        try await openIfNeeded(for: action, arguments)
        switch action {
        case .apps:
            return try Self.json(NSWorkspace.shared.runningApplications.filter(Self.isForPeople).map(App.init))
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
        case .scroll:
            return try scroll(arguments)
        case .drag:
            return try drag(arguments)
        case .set:
            let hand = try acting(arguments)
            return try Self.json(
                hand.set(
                    hand.element(arguments["ref"]?.stringValue ?? ""), to: arguments["text"]?.stringValue ?? ""))
        case .select:
            let (hand, element) = try keyboard(arguments)
            return try Self.json(hand.select(arguments["text"]?.stringValue, in: element))
        case .menu:
            let (outcome, items) = try acting(arguments).choose(Self.path(arguments))
            return items.isEmpty ? try Self.json(outcome) : try Self.json(TextReport(items: items))
        case .read:
            return try await read(arguments)
        case .screenshot:
            return try await screenshot(arguments)
        case .steps, .wait:
            // The dispatcher runs each step as an action of its own, and waits between two looks.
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
            kept.hand.screen.describeBriefly()
            hands[pid] = nil
        }
        if !hands.isEmpty { tidyLater() }
    }

    // MARK: - Actions - Target

    /// The app the arguments name, as it is now, and what `action` would press
    /// there. Throws for an app agents never use.
    func target(of action: BrowserComputerAction, arguments: [String: JSONValue]) throws -> ComputerTarget {
        if action == .open { return try installed(arguments).target }
        // Any action opens an app that isn't.
        if running(arguments).isEmpty, let target = try? installed(arguments).target {
            return target
        }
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
            guard let point = Self.point(arguments) else { return ([], false) }
            return hand.weigh(clicking: hand.screen.element(at: point))
        case .key:
            let key = arguments["key"]?.stringValue?.lowercased() ?? ""
            return ["return", "enter", "space", " "].contains(key) ? hand.weighKey() : ([], false)
        case .type:
            let presses = arguments["text"]?.stringValue?.contains(where: \.isNewline) == true
            return presses ? hand.weighKey() : ([], false)
        case .set, .drag:
            guard let ref = arguments["ref"]?.stringValue else {
                return hand.weigh(clicking: Self.point(arguments).flatMap(hand.screen.element))
            }
            return (try? hand.element(ref)).map { hand.weigh(clicking: $0) } ?? ([], false)
        case .menu:
            return hand.weigh(choosing: Self.path(arguments))
        case .apps, .windows, .tree, .open, .scroll, .select, .read, .wait, .screenshot, .steps:
            return ([], false)
        }
    }

    // MARK: - Actions - Apps

    /// Whether the person sees `app`: in the Dock, or as an icon in the menu bar.
    private static func isForPeople(_ app: NSRunningApplication) -> Bool {
        app.activationPolicy == .regular
            || app.activationPolicy == .accessory
                && (app.bundleIdentifier == "com.apple.controlcenter"
                    || app.bundleURL?.path.hasPrefix("/System/") == false && app.bundleURL?.pathExtension == "app"
                        && app.bundleURL?.path.contains(".app/") == false)
    }

    /// The running apps with every name the arguments give.
    private func running(_ arguments: Arguments) -> [NSRunningApplication] {
        let bundleID = arguments["bundleId"]?.stringValue
        let name = arguments["app"]?.stringValue
        return NSWorkspace.shared.runningApplications.filter { app in
            app.activationPolicy != .prohibited && !app.isTerminated
                && bundleID.map { app.bundleIdentifier?.caseInsensitiveCompare($0) == .orderedSame } ?? true
                && name.map { Self.matches($0, bundleID: app.bundleIdentifier, names: Self.names(of: app)) } ?? true
        }
    }

    /// The running app the arguments name, by every name they give.
    private func resolve(_ arguments: Arguments, changes: Bool = false) throws -> NSRunningApplication {
        let named = running(arguments)
        let pid = arguments["pid"]?.intValue
        let shown = arguments["app"]?.stringValue ?? arguments["bundleId"]?.stringValue ?? "The app"
        guard !named.isEmpty else {
            throw BrowserBridgeError.scriptError("No app named \(shown) is installed.")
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

    /// Opens the app for an action on one that isn't open, and waits a moment for its window.
    private func openIfNeeded(for action: BrowserComputerAction, _ arguments: Arguments) async throws {
        guard ![.apps, .open].contains(action), arguments["app"] != nil || arguments["bundleId"] != nil,
            running(arguments).isEmpty, (try? installed(arguments)) != nil
        else { return }
        _ = try await open(arguments)
        for _ in 0..<50 {
            if let app = running(arguments).first, (try? hand(for: app).read(refsExpireInSeconds: 0))?.hasWindow == true
            {
                return
            }
            try await Task.sleep(for: .milliseconds(80))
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
        // One app shows all its windows, and all apps what is in sight.
        let windows = pid.map { OhmMacComputerWindow.windows(of: pid_t($0)) } ?? OhmMacComputerWindow.onScreen()
        let reports = windows.compactMap { window -> WindowReport? in
            guard window.layer == 0, let app = apps[window.pid],
                // What a password manager or a private Ohm window is titled stays with the person.
                (try? Self.allow(
                    bundleID: app.bundleIdentifier, names: Self.names(of: app), pid: window.pid, arguments: arguments,
                    changes: false)) != nil
            else { return nil }
            return WindowReport(
                windowId: window.id, app: app.localizedName ?? "", bundleId: app.bundleIdentifier, pid: window.pid,
                title: window.title, bounds: ComputerBounds(window.bounds), isHidden: window.isOnScreen ? nil : true)
        }
        return try Self.json(reports)
    }

    /// The window `windowId` names, or nil when the arguments give none.
    private func window(_ arguments: Arguments, of app: NSRunningApplication) throws -> OhmMacComputerWindow? {
        guard let id = arguments["windowId"]?.intValue else { return nil }
        let found = OhmMacComputerWindow.windows(of: app.processIdentifier).first { Int($0.id) == id }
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
        // What the last action opened is what the person sees next.
        let working = hand.screen.workingWindow
        DispatchQueue.main.async { OhmUsedApps.shared.attend(to: working) }
        return try Self.json(
            hand.read(
                window: try window(arguments, of: app).map { try element(of: $0, in: hand) },
                maxDepth: arguments["depth"]?.intValue ?? 40, maxNodes: arguments["maxNodes"]?.intValue ?? 800,
                refsExpireInSeconds: Int(Self.refLifetime.components.seconds)))
    }

    /// The hand for an action that changes the app the arguments name.
    private func acting(_ arguments: Arguments) throws -> ComputerHand<OhmMacComputerScreen> {
        try Self.requireAccessibility()
        let hand = hand(for: try resolve(arguments, changes: true))
        if arguments["front"]?.boolValue == true { hand.worksOnlyInFront() }
        return hand
    }

    private func click(_ arguments: Arguments) throws -> String {
        let hand = try acting(arguments)
        let click = ComputerClick(
            isRight: arguments["button"]?.stringValue == "right", count: arguments["count"]?.intValue ?? 1,
            flags: Self.flags(arguments).rawValue)
        if let ref = arguments["ref"]?.stringValue { return try Self.json(hand.click(hand.element(ref), click)) }
        return try Self.json(hand.click(at: place(arguments, "ref", "x", "y", in: hand), click))
    }

    private func scroll(_ arguments: Arguments) throws -> String {
        let hand = try acting(arguments)
        return try Self.json(
            hand.scroll(
                arguments["ref"]?.stringValue.map(hand.element)
                    ?? Self.point(arguments).flatMap(hand.screen.element),
                arguments["direction"]?.stringValue.flatMap(ComputerDirection.init),
                pages: arguments["pages"]?.intValue ?? 1))
    }

    private func drag(_ arguments: Arguments) throws -> String {
        let hand = try acting(arguments)
        return try Self.json(
            hand.drag(
                from: place(arguments, "ref", "x", "y", in: hand),
                to: place(arguments, "toRef", "toX", "toY", in: hand),
                near: arguments["ref"]?.stringValue.map(hand.element), flags: Self.flags(arguments).rawValue))
    }

    private static func point(_ arguments: Arguments, _ x: String = "x", _ y: String = "y") -> CGPoint? {
        guard let x = arguments[x]?.doubleValue, let y = arguments[y]?.doubleValue else { return nil }
        return CGPoint(x: x, y: y)
    }

    private static func path(_ arguments: Arguments) -> [String] {
        arguments["path"]?.arrayValue?.compactMap(\.stringValue) ?? []
    }

    /// The place on screen `ref`, or `x` and `y`, name, which must be inside a window of the app.
    private func place(
        _ arguments: Arguments, _ ref: String, _ x: String, _ y: String, in hand: ComputerHand<OhmMacComputerScreen>
    ) throws -> CGPoint {
        if let ref = arguments[ref]?.stringValue { return try hand.place(of: hand.element(ref)) }
        guard let point = Self.point(arguments, x, y) else {
            throw BrowserBridgeError.scriptError("That needs a `\(ref)`, or `\(x)` and `\(y)`.")
        }
        let window = try window(arguments, of: hand.screen.app)
        let under = OhmMacComputerWindow.onScreen().contains {
            $0.pid == hand.screen.app.processIdentifier && $0.bounds.contains(point)
                && (window == nil || $0.id == window?.id)
        }
        guard under else {
            let place = "\(window == nil ? "a window" : "that window") of \(hand.screen.app.localizedName ?? "the app")"
            throw BrowserBridgeError.scriptError("\(Int(point.x)), \(Int(point.y)) is not inside \(place).")
        }
        return point
    }

    /// All the text of a control, or what is selected. An app that doesn't tell copies it, and the person's clipboard
    /// comes back as it was.
    private func read(_ arguments: Arguments) async throws -> String {
        try Self.requireAccessibility()
        let hand = hand(for: try resolve(arguments))
        let element = try arguments["ref"]?.stringValue.map(hand.element)
        var text = try hand.text(of: element)
        if element == nil, text?.isEmpty != false {
            let clipboard = await HeldClipboard()
            // A Copy that is off says that nothing is selected, and a read never brings the app forward.
            if hand.screen.pressMenuItem(for: .copy) { text = await clipboard.takeCopied() }
        }
        guard let text, !text.isEmpty else {
            throw BrowserBridgeError.scriptError(
                element == nil ? "Nothing is selected, or the app doesn't say what." : "That control holds no text.")
        }
        return try Self.json(TextReport(text: text))
    }

    private func type(_ arguments: Arguments) throws -> String {
        let (hand, element) = try keyboard(arguments)
        return try Self.json(
            hand.type(
                arguments["text"]?.stringValue ?? "", into: element, replaces: arguments["replace"]?.boolValue ?? false)
        )
    }

    private func press(_ stroke: ComputerStroke, _ arguments: Arguments) throws -> String {
        let (hand, element) = try keyboard(arguments)
        return try Self.json(
            hand.press(stroke, on: element))
    }

    /// The hand and the control, or window, the keyboard is for.
    private func keyboard(
        _ arguments: Arguments
    ) throws -> (ComputerHand<OhmMacComputerScreen>, OhmMacComputerScreen.Element?) {
        let hand = try acting(arguments)
        if let ref = arguments["ref"]?.stringValue { return (hand, try hand.element(ref)) }
        if let window = try window(arguments, of: hand.screen.app) {
            hand.screen.makeMain(try element(of: window, in: hand))
        }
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

    private static func flags(_ arguments: Arguments) -> CGEventFlags {
        (arguments["modifiers"]?.arrayValue ?? []).reduce(into: []) { flags, modifier in
            flags.formUnion(modifier.stringValue.flatMap { modifierFlags[$0] } ?? [])
        }
    }

    /// The key the arguments name on the person's keyboard layout, which
    /// macOS answers only on the main thread.
    @MainActor
    private static func stroke(_ arguments: [String: JSONValue]) throws -> ComputerStroke {
        let name = arguments["key"]?.stringValue ?? ""
        let flags = flags(arguments)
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
        guard let window = try window(arguments, of: app) ?? OhmMacComputerScreen(app).workingWindow else {
            throw BrowserBridgeError.scriptError("\(app.localizedName ?? "The app") shows no window to capture.")
        }
        if AXIsProcessTrusted() { hand(for: app).refresh() }
        let sides = arguments["region"]?.arrayValue?.compactMap(\.doubleValue)
        let region = sides.map { CGRect(x: $0[0], y: $0[1], width: $0[2], height: $0[3]) }?.intersection(window.bounds)
        do {
            let pictures = try await OhmWindowPictures(window, side: region == nil ? Self.imageSide : .infinity)
            guard let (image, scale) = try await pictures.picture(of: region),
                let jpeg = NSBitmapImageRep(cgImage: image).representation(
                    using: .jpeg, properties: [.compressionFactor: 0.75])
            else {
                throw BrowserBridgeError.scriptError(
                    "That window doesn't say what in it is secret, so there is no picture of it.")
            }
            return try Self.json(
                ScreenshotReport(
                    base64JPEG: jpeg.base64EncodedString(), width: image.width, height: image.height,
                    windowId: window.id, bounds: ComputerBounds(region ?? window.bounds),
                    pixelsPerPoint: Double(scale)))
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

    private nonisolated(unsafe) static let answerEncoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return encoder
    }()

    private static func json(_ value: some Encodable) throws -> String {
        String(decoding: try answerEncoder.encode(value), as: UTF8.self)
    }
}
