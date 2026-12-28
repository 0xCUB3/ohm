import AppKit
import ApplicationServices
import Carbon.HIToolbox
import OhmAgentRuntime
import Synchronization

/// Runs the `computer` tool on this Mac's other apps via public Accessibility and capture APIs on per-PID serial
/// queues so distinct apps execute concurrently. Foreground-only actions coordinate via `ForegroundMutex`.
/// Refuses Ohm itself, password managers, and security prompts; verifies `pid`/`windowId` ownership and
/// always-ask naming before acting.
final class OhmMacComputer: Sendable {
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
        let isHidden: Bool?
    }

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
        let pixelsPerPoint: Double
    }

    private struct HandKey: Hashable, Sendable {
        let agentID: UUID?
        let pid: pid_t
        let windowID: CGWindowID?
        var panelID: CGWindowID?
    }

    private final class Kept: @unchecked Sendable {
        let hand: ComputerHand<OhmMacComputerScreen>
        var lastUse: ContinuousClock.Instant

        init(hand: ComputerHand<OhmMacComputerScreen>, lastUse: ContinuousClock.Instant) {
            self.hand = hand
            self.lastUse = lastUse
        }
    }

    private struct State {
        var queues: [pid_t: DispatchQueue] = [:]
        var hands: [HandKey: Kept] = [:]
        var lastRef = 0
        var tidying: Task<Void, Never>?
    }

    private final class CancellationFlag: Sendable {
        private let flag = Mutex(false)
        var isCancelled: Bool { flag.withLock { $0 } }
        func cancel() { flag.withLock { $0 = true } }
    }

    private typealias Arguments = [String: JSONValue]

    // MARK: - Static Variables

    static let shared = OhmMacComputer()
    static let askEnabledKey = "ohm.ask.computerUseEnabled"
    static let commandLineEnabledKey = "ohm.cli.computerUseEnabled"
    private static let refLifetime: Duration = .seconds(300)
    private static let imageSide: CGFloat = 1_280
    private static let keyCodes: [String: Int] = [
        "return": kVK_Return, "enter": kVK_Return, "tab": kVK_Tab, "space": kVK_Space, "escape": kVK_Escape,
        "esc": kVK_Escape, "backspace": kVK_Delete, "delete": kVK_Delete, "forwarddelete": kVK_ForwardDelete,
        "up": kVK_UpArrow, "down": kVK_DownArrow, "left": kVK_LeftArrow, "right": kVK_RightArrow,
        "arrowup": kVK_UpArrow, "arrowdown": kVK_DownArrow, "arrowleft": kVK_LeftArrow, "arrowright": kVK_RightArrow,
        "home": kVK_Home, "end": kVK_End, "pageup": kVK_PageUp, "pagedown": kVK_PageDown,
        "f1": kVK_F1, "f2": kVK_F2, "f3": kVK_F3, "f4": kVK_F4, "f5": kVK_F5, "f6": kVK_F6,
        "f7": kVK_F7, "f8": kVK_F8, "f9": kVK_F9, "f10": kVK_F10, "f11": kVK_F11, "f12": kVK_F12,
    ]
    private static let modifierFlags: [String: CGEventFlags] = [
        "command": .maskCommand, "shift": .maskShift, "option": .maskAlternate, "control": .maskControl,
        "fn": .maskSecondaryFn,
    ]

    static var isEnabled: Bool { isTurnedOn(askEnabledKey, otherwise: true) }
    static var isEnabledForCommandLine: Bool { isTurnedOn(commandLineEnabledKey, otherwise: false) }

    /// Isolated launches share installed preferences, so only the environment flag enables computer use there.
    private static func isTurnedOn(_ key: String, otherwise unset: Bool) -> Bool {
        if ProcessInfo.processInfo.environment["OHM_ENABLE_COMPUTER_USE"] == "1" { return true }
        return !BrowserLaunchEnvironment.current.requiresIsolation
            && UserDefaults.standard.object(forKey: key) as? Bool ?? unset
    }

    // MARK: - Variables

    private let state = Mutex(State())

    // MARK: - Initializers

    private init() { AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 2) }

    // MARK: - Actions

    func execute(action name: String, arguments: [String: JSONValue], agentID: UUID? = nil) async throws -> String {
        guard let action = BrowserComputerAction(rawValue: name) else {
            throw BrowserBridgeError.unsupportedAction("computer(\(name))")
        }
        try await openIfNeeded(for: action, arguments, agentID: agentID)
        switch action {
        case .apps: return try Self.json(NSWorkspace.shared.runningApplications.filter(Self.isForPeople).map(App.init))
        case .open: return try await open(arguments)
        case .windows: return try listWindows(arguments)
        case .screenshot: return try await screenshot(arguments, agentID: agentID)
        case .steps, .wait: throw BrowserBridgeError.unsupportedAction("computer(\(name))")
        case .tree, .click, .type, .key, .scroll, .drag, .set, .select, .menu, .read:
            return try await executeControlAction(action, arguments: arguments, agentID: agentID)
        }
    }

    private func executeControlAction(
        _ action: BrowserComputerAction, arguments: Arguments, agentID: UUID?
    ) async throws -> String {
        try Self.requireAccessibility()
        let changes = action != .tree && action != .read
        let app = try resolve(arguments, changes: changes)
        let pid = app.processIdentifier
        let resolvedStroke = action == .key ? try await Self.stroke(arguments) : nil
        let targetWindow = try window(arguments, of: app) ?? OhmMacComputerScreen(app).workingWindow
        try await claimWindow(targetWindow, app: app, agentID: agentID)
        attend(to: targetWindow, by: agentID)

        let key = HandKey(agentID: agentID, pid: pid, windowID: targetWindow?.id)
        let isExplicitFront = changes && arguments["front"]?.boolValue == true

        // Always enter the PID queue before acquiring ForegroundMutex so background escalation and explicit
        // foreground actions follow one lock order (queue -> ForegroundMutex) and cannot deadlock.
        return try await run(on: pid) { isCancelled in
            let hand = self.hand(for: key, app: app)
            hand.screen.setCancellationCheck(isCancelled)
            defer {
                hand.screen.setCancellationCheck { false }
                hand.screen.stepBack()
            }
            if isCancelled() { throw CancellationError() }
            if changes { try hand.screen.continueForeground() }
            return try hand.withFrontRequested(isExplicitFront) {
                try self.dispatch(action, arguments: arguments, hand: hand, stroke: resolvedStroke)
            }
        }
    }

    private func dispatch(
        _ action: BrowserComputerAction, arguments: Arguments, hand: ComputerHand<OhmMacComputerScreen>,
        stroke: ComputerStroke?
    ) throws -> String {
        switch action {
        case .tree: return try readTree(arguments, hand: hand)
        case .click: return try click(arguments, hand: hand)
        case .type: return try type(arguments, hand: hand)
        case .key:
            guard let stroke else { throw BrowserBridgeError.scriptError("Missing resolved keystroke.") }
            return try press(stroke, arguments, hand: hand)
        case .scroll: return try scroll(arguments, hand: hand)
        case .drag: return try drag(arguments, hand: hand)
        case .set:
            let ref = arguments["ref"]?.stringValue ?? ""
            return try Self.json(hand.set(hand.element(ref), to: arguments["text"]?.stringValue ?? ""))
        case .select:
            let element = try keyboardTarget(arguments, hand: hand)
            return try Self.json(hand.select(arguments["text"]?.stringValue, in: element))
        case .menu:
            let (outcome, items) = try hand.choose(Self.path(arguments))
            return try items.isEmpty ? Self.json(outcome) : Self.json(TextReport(items: items))
        case .read: return try read(arguments, hand: hand)
        case .apps, .open, .windows, .screenshot, .steps, .wait:
            throw BrowserBridgeError.unsupportedAction("computer(\(action.rawValue))")
        }
    }

    func queue(for pid: pid_t) -> DispatchQueue {
        state.withLock { state in
            if let existing = state.queues[pid] { return existing }
            let created = DispatchQueue(label: "app.ohm.computer-use.\(pid)", qos: .userInitiated)
            state.queues[pid] = created
            return created
        }
    }

    func run<T: Sendable>(
        on pid: pid_t, operation: @Sendable @escaping (@escaping @Sendable () -> Bool) throws -> T
    ) async throws -> T {
        let queue = queue(for: pid)
        let cancelFlag = CancellationFlag()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                queue.async {
                    do {
                        continuation.resume(returning: try operation { cancelFlag.isCancelled })
                    } catch {
                        continuation.resume(throwing: error)
                    }
                }
            }
        } onCancel: {
            cancelFlag.cancel()
        }
    }

    func removeResources(for pid: pid_t) {
        let removedHands = state.withLock { state -> [Kept] in
            state.queues.removeValue(forKey: pid)
            var removed: [Kept] = []
            for (key, kept) in state.hands where key.pid == pid {
                removed.append(kept)
                state.hands.removeValue(forKey: key)
            }
            return removed
        }
        for kept in removedHands { kept.hand.screen.describeBriefly() }
    }

    private func hand(for key: HandKey, app: NSRunningApplication) -> ComputerHand<OhmMacComputerScreen> {
        // Keep panel refs separate from the host and from a nested Go to Folder sheet.
        var key = key
        key.panelID = OhmMacComputerScreen(app, targetWindowID: key.windowID).panelWindowID
        let (hand, shouldSchedule) = state.withLock { state -> (ComputerHand<OhmMacComputerScreen>, Bool) in
            if let existing = state.hands[key] {
                existing.lastUse = .now
                return (existing.hand, state.tidying == nil)
            }
            let screen = OhmMacComputerScreen(app, targetWindowID: key.windowID, agentID: key.agentID)
            let created = ComputerHand(
                screen: screen, name: app.localizedName ?? "", pid: key.pid, allowsAutoForeground: false
            ) { [weak self] in
                self?.newRef() ?? "c0"
            }
            state.hands[key] = Kept(hand: created, lastUse: .now)
            return (created, true)
        }
        if shouldSchedule { tidyLater() }
        return hand
    }

    private func newRef() -> String {
        state.withLock { state in
            state.lastRef += 1
            return "c\(state.lastRef)"
        }
    }

    private func tidyLater() {
        let next = Task { [weak self] in
            guard (try? await Task.sleep(for: Self.refLifetime)) != nil else { return }
            self?.tidy()
        }
        let previous = state.withLock { state -> Task<Void, Never>? in
            let old = state.tidying
            state.tidying = next
            return old
        }
        previous?.cancel()
    }

    private func tidy() {
        let (expired, hasRemaining) = state.withLock { state -> ([Kept], Bool) in
            var expired: [Kept] = []
            for (key, kept) in state.hands where kept.lastUse + Self.refLifetime <= .now {
                expired.append(kept)
                state.hands.removeValue(forKey: key)
            }
            state.tidying = nil
            return (expired, !state.hands.isEmpty)
        }
        for kept in expired { kept.hand.screen.describeBriefly() }
        if hasRemaining { tidyLater() }
    }

    private static func windowConflictError(_ window: OhmMacComputerWindow, app: NSRunningApplication)
        -> BrowserBridgeError
    {
        .scriptError(
            "Window \(window.id) of \(app.localizedName ?? "the app") is currently in use by another agent.")
    }

    private func claimWindow(_ window: OhmMacComputerWindow?, app: NSRunningApplication, agentID: UUID?) async throws {
        guard let window, let agentID else { return }
        let bundleID = app.bundleIdentifier
        let pid = app.processIdentifier
        let claimed = await MainActor.run {
            OhmUsedApps.shared.claim(windowID: window.id, by: agentID, bundleID: bundleID, pid: pid)
        }
        guard claimed else { throw Self.windowConflictError(window, app: app) }
    }

    // MARK: - Actions - Target

    func target(of action: BrowserComputerAction, arguments: [String: JSONValue], agentID: UUID? = nil) async throws
        -> ComputerTarget
    {
        if action == .open { return try installed(arguments).target }
        if running(arguments).isEmpty, let target = try? installed(arguments).target { return target }
        let app = try resolve(arguments)
        let target = Self.target(bundleID: app.bundleIdentifier, names: Self.names(of: app))
        guard action != .windows else { return target }
        let targetWindow = try window(arguments, of: app) ?? OhmMacComputerScreen(app).workingWindow
        if let targetWindow, let agentID {
            let blocked = await MainActor.run { OhmUsedApps.shared.inUse(targetWindow.id, excluding: agentID) }
            if blocked { throw Self.windowConflictError(targetWindow, app: app) }
        }
        let missing: ComputerPermission? =
            action == .screenshot
            ? BrowserSystemPermissionMonitor.isAllowedNow(.screenRecording) ? nil : .screenRecording
            : BrowserSystemPermissionMonitor.isAllowedNow(.accessibility) ? nil : .accessibility
        let key = HandKey(agentID: agentID, pid: app.processIdentifier, windowID: targetWindow?.id)
        let (presses, pays): ([String], Bool) =
            missing == nil
            ? try await run(on: app.processIdentifier) { _ in self.weigh(action, arguments, key: key, app: app) }
            : ([], false)
        return ComputerTarget(
            app: target.app, protection: target.protection, missing: missing, presses: presses, pays: pays)
    }

    private static func protection(bundleID: String?, names: [String]) -> BrowserComputerAppProtection {
        let protections = names.map { BrowserComputerAppProtection(bundleID: bundleID, appName: $0) }
        return protections.contains(.refused) ? .refused : protections.contains(.alwaysAsk) ? .alwaysAsk : .standard
    }

    private static func target(bundleID: String?, names: [String]) -> ComputerTarget {
        ComputerTarget(
            app: ComputerApp(name: names.first ?? "", bundleID: bundleID ?? names.first ?? ""),
            protection: protection(bundleID: bundleID, names: names))
    }

    private func weigh(
        _ action: BrowserComputerAction, _ arguments: Arguments, key: HandKey, app: NSRunningApplication
    ) -> (names: [String], pays: Bool) {
        let hand = hand(for: key, app: app)
        switch action {
        case .click, .set, .drag:
            if let ref = arguments["ref"]?.stringValue {
                return (try? hand.element(ref)).map { hand.weigh(clicking: $0) } ?? ([], false)
            }
            guard let point = Self.point(arguments) else {
                return action == .click ? ([], false) : hand.weigh(clicking: nil)
            }
            return hand.weigh(clicking: hand.screen.element(at: point))
        case .key:
            return ["return", "enter", "space", " "].contains(arguments["key"]?.stringValue?.lowercased() ?? "")
                ? hand.weighKey() : ([], false)
        case .type:
            return arguments["text"]?.stringValue?.contains(where: \.isNewline) == true ? hand.weighKey() : ([], false)
        case .menu:
            return hand.weigh(choosing: Self.path(arguments))
        case .apps, .windows, .tree, .open, .scroll, .select, .read, .wait, .screenshot, .steps:
            return ([], false)
        }
    }

    // MARK: - Actions - Apps

    private static func isForPeople(_ app: NSRunningApplication) -> Bool {
        app.activationPolicy == .regular
            || app.activationPolicy == .accessory
                && (app.bundleIdentifier == "com.apple.controlcenter"
                    || app.bundleURL?.path.hasPrefix("/System/") == false && app.bundleURL?.pathExtension == "app"
                        && app.bundleURL?.path.contains(".app/") == false)
    }

    private static func running(bundleID: String?, name: String?) -> [NSRunningApplication] {
        NSWorkspace.shared.runningApplications.filter { app in
            app.activationPolicy != .prohibited && !app.isTerminated
                && bundleID.map { app.bundleIdentifier?.caseInsensitiveCompare($0) == .orderedSame } ?? true
                && name.map { matches($0, bundleID: app.bundleIdentifier, names: names(of: app)) } ?? true
        }
    }

    private func running(_ arguments: Arguments) -> [NSRunningApplication] {
        Self.running(bundleID: arguments["bundleId"]?.stringValue, name: arguments["app"]?.stringValue)
    }

    private func resolve(_ arguments: Arguments, changes: Bool = false) throws -> NSRunningApplication {
        let named = running(arguments)
        let pid = arguments["pid"]?.intValue
        let shown = arguments["app"]?.stringValue ?? arguments["bundleId"]?.stringValue ?? "The app"
        guard !named.isEmpty else { throw BrowserBridgeError.scriptError("No app named \(shown) is installed.") }
        let found = named.filter { app in pid.map { Int(app.processIdentifier) == $0 } ?? true }
        guard let app = found.first(where: { $0.activationPolicy == .regular }) ?? found.first else {
            throw BrowserBridgeError.scriptError("pid \(pid ?? 0) does not belong to \(shown).")
        }
        try Self.allow(
            bundleID: app.bundleIdentifier, names: Self.names(of: app), pid: app.processIdentifier,
            arguments: arguments, changes: changes)
        return app
    }

    private static func allow(
        bundleID: String?, names: [String], pid: pid_t? = nil, arguments: Arguments, changes: Bool
    ) throws {
        let protection = protection(bundleID: bundleID, names: names)
        guard protection != .refused, pid != getpid(), bundleID != OhmMacComputerScreen.panelService else {
            throw BrowserBridgeError.unsupportedAction(
                "Computer use never reaches Ohm itself, password managers or system security prompts.")
        }
        let asked = BrowserComputerAppProtection(
            bundleID: arguments["bundleId"]?.stringValue, appName: arguments["app"]?.stringValue)
        guard !changes || protection != .alwaysAsk || asked == .alwaysAsk else {
            throw BrowserBridgeError.unsupportedAction(
                "That app always needs the user to approve. Name it by bundleId \(bundleID ?? "").")
        }
    }

    private static func names(of app: NSRunningApplication) -> [String] {
        [app.localizedName, app.bundleURL?.deletingPathExtension().lastPathComponent].compactMap { $0 }
            + (app.localizedName == nil && app.bundleURL == nil ? [""] : [])
    }

    private static func matches(_ given: String, bundleID: String?, names: [String]) -> Bool {
        let given = given.lowercased()
        return given == bundleID?.lowercased() || names.contains { $0.lowercased() == fileName(given) }
    }

    private static func fileName(_ name: String) -> String {
        let last = name.split(separator: "/").last.map(String.init) ?? name
        return last.lowercased().hasSuffix(".app") ? String(last.dropLast(4)) : last
    }

    private func open(_ arguments: Arguments, explicitly: Bool = true) async throws -> String {
        let (url, target) = try installed(arguments)
        let config = NSWorkspace.OpenConfiguration()
        config.activates = explicitly && arguments["front"]?.boolValue == true
        do {
            return try Self.json(App(await NSWorkspace.shared.openApplication(at: url, configuration: config)))
        } catch {
            throw BrowserBridgeError.scriptError("\(target.app.name) did not open: \(error.localizedDescription)")
        }
    }

    private func openIfNeeded(for action: BrowserComputerAction, _ arguments: Arguments, agentID: UUID?) async throws {
        guard ![.apps, .open].contains(action), arguments["app"] != nil || arguments["bundleId"] != nil,
            running(arguments).isEmpty, (try? installed(arguments)) != nil
        else { return }
        _ = try await open(arguments, explicitly: false)
        for _ in 0..<50 {
            if let app = running(arguments).first {
                let key = HandKey(agentID: agentID, pid: app.processIdentifier, windowID: nil)
                let hasWindow = try? await run(on: app.processIdentifier) { _ in
                    (try? self.hand(for: key, app: app).read(refsExpireInSeconds: 0))?.hasWindow == true
                }
                if hasWindow == true { return }
            }
            try await Task.sleep(for: .milliseconds(80))
        }
    }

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
        let live = running(bundleID: nil, name: name).first { $0.activationPolicy == .regular }
        if let url = live?.bundleURL ?? workspace.urlForApplication(withBundleIdentifier: name) { return url }
        return [
            "/Applications", "/Applications/Utilities", "/System/Applications", "/System/Applications/Utilities",
            NSHomeDirectory() + "/Applications",
        ].map { URL(filePath: $0).appending(path: fileName(name) + ".app") }
            .first { FileManager.default.fileExists(atPath: $0.path) }
    }

    // MARK: - Actions - Windows

    private func listWindows(_ arguments: Arguments) throws -> String {
        let target = arguments["app"] == nil && arguments["bundleId"] == nil ? nil : try resolve(arguments)
        let pid = target.map { Int($0.processIdentifier) } ?? arguments["pid"]?.intValue
        let apps = Dictionary(
            uniqueKeysWithValues: NSWorkspace.shared.runningApplications.map { ($0.processIdentifier, $0) })
        let windows = pid.map { OhmMacComputerWindow.windows(of: pid_t($0)) } ?? OhmMacComputerWindow.onScreen()
        return try Self.json(
            windows.compactMap { window -> WindowReport? in
                guard window.layer == 0, let app = apps[window.pid],
                    (try? Self.allow(
                        bundleID: app.bundleIdentifier, names: Self.names(of: app), pid: window.pid,
                        arguments: arguments, changes: false)) != nil
                else { return nil }
                return WindowReport(
                    windowId: window.id, app: app.localizedName ?? "", bundleId: app.bundleIdentifier,
                    pid: window.pid, title: window.title, bounds: ComputerBounds(window.bounds),
                    isHidden: window.isOnScreen ? nil : true)
            })
    }

    private func window(_ arguments: Arguments, of app: NSRunningApplication) throws -> OhmMacComputerWindow? {
        guard let id = arguments["windowId"]?.intValue else { return nil }
        guard let found = OhmMacComputerScreen(app).lease(for: id) else {
            throw BrowserBridgeError.scriptError(
                "windowId \(id) is not a window \(app.localizedName ?? "the app") shows now. Use computer windows.")
        }
        return found
    }

    // MARK: - Actions - Controls

    private func attend(to window: OhmMacComputerWindow?, by agentID: UUID?) {
        guard let window else { return }
        DispatchQueue.main.async { OhmUsedApps.shared.attend(to: window, by: agentID) }
    }

    private func readTree(_ arguments: Arguments, hand: ComputerHand<OhmMacComputerScreen>) throws -> String {
        try Self.json(
            hand.read(
                window: try hand.screen.panelWindowID == nil
                    ? window(arguments, of: hand.screen.app).map { try element(of: $0, in: hand) } : nil,
                maxDepth: arguments["depth"]?.intValue ?? 40, maxNodes: arguments["maxNodes"]?.intValue ?? 800,
                refsExpireInSeconds: Int(Self.refLifetime.components.seconds)))
    }

    private func click(_ arguments: Arguments, hand: ComputerHand<OhmMacComputerScreen>) throws -> String {
        let ref = arguments["ref"]?.stringValue
        let click = ComputerClick(
            isRight: arguments["button"]?.stringValue == "right", count: arguments["count"]?.intValue ?? 1,
            flags: Self.flags(arguments).rawValue)
        return try Self.json(
            ref.map { try hand.click(hand.element($0), click) }
                ?? hand.click(at: place(arguments, "ref", "x", "y", in: hand), click))
    }

    private func scroll(_ arguments: Arguments, hand: ComputerHand<OhmMacComputerScreen>) throws -> String {
        let target: OhmMacComputerScreen.Element?
        if let ref = arguments["ref"]?.stringValue {
            let resolved = try hand.element(ref)
            guard hand.screen.owns(resolved) else {
                let targetDesc = hand.screen.targetWindowID.map { "windowId \($0)" } ?? "the leased window"
                throw BrowserBridgeError.scriptError("Element \(ref) is outside \(targetDesc).")
            }
            target = resolved
        } else if arguments["x"] != nil || arguments["y"] != nil {
            let point = try place(arguments, "ref", "x", "y", in: hand)
            guard let hit = hand.screen.element(at: point) else {
                let targetDesc = hand.screen.targetWindowID.map { "windowId \($0)" } ?? "that point"
                let appName = hand.screen.app.localizedName ?? "the app"
                throw BrowserBridgeError.scriptError(
                    "\(Int(point.x)), \(Int(point.y)) is not reachable inside \(targetDesc) of \(appName).")
            }
            target = hit
        } else {
            _ = try hand.screen.requireLeasedWindow()
            target = nil
        }
        return try Self.json(
            hand.scroll(
                target, arguments["direction"]?.stringValue.flatMap(ComputerDirection.init),
                pages: arguments["pages"]?.intValue ?? 1))
    }

    private func drag(_ arguments: Arguments, hand: ComputerHand<OhmMacComputerScreen>) throws -> String {
        try Self.json(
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

    private func place(
        _ arguments: Arguments, _ ref: String, _ x: String, _ y: String, in hand: ComputerHand<OhmMacComputerScreen>
    ) throws -> CGPoint {
        if let ref = arguments[ref]?.stringValue { return try hand.place(of: hand.element(ref)) }
        guard let point = Self.point(arguments, x, y) else {
            throw BrowserBridgeError.scriptError("That needs a `\(ref)`, or `\(x)` and `\(y)`.")
        }
        let appName = hand.screen.app.localizedName ?? "the app"
        if let leasedID = hand.screen.targetWindowID {
            guard let leased = hand.screen.displayWindow else {
                throw BrowserBridgeError.scriptError(
                    "windowId \(leasedID) is no longer open for \(appName). Use computer windows.")
            }
            guard leased.isOnScreen, leased.bounds.contains(point) else {
                throw BrowserBridgeError.scriptError(
                    "\(Int(point.x)), \(Int(point.y)) is not inside windowId \(leasedID) of \(appName).")
            }
            return point
        }
        let under = OhmMacComputerWindow.onScreen().contains {
            $0.pid == hand.screen.app.processIdentifier && $0.bounds.contains(point)
        }
        guard under else {
            throw BrowserBridgeError.scriptError(
                "\(Int(point.x)), \(Int(point.y)) is not inside a window of \(appName).")
        }
        return point
    }

    /// Reads text from `element` or the focused selection using Accessibility only, never touching the pasteboard.
    static func readText<Screen: ComputerScreen>(
        from element: Screen.Element?, using hand: ComputerHand<Screen>
    ) throws -> String {
        let text = try hand.text(of: element)
        guard let text, !text.isEmpty else {
            throw BrowserBridgeError.scriptError(
                element == nil
                    ? "Selection text is unavailable via Accessibility, or nothing is selected."
                    : "That control holds no text.")
        }
        return text
    }

    private func read(_ arguments: Arguments, hand: ComputerHand<OhmMacComputerScreen>) throws -> String {
        let element = try arguments["ref"]?.stringValue.map(hand.element)
        return try Self.json(TextReport(text: try Self.readText(from: element, using: hand)))
    }

    private func type(_ arguments: Arguments, hand: ComputerHand<OhmMacComputerScreen>) throws -> String {
        let element = try keyboardTarget(arguments, hand: hand)
        let replaces = arguments["replace"]?.boolValue ?? false
        return try Self.json(hand.type(arguments["text"]?.stringValue ?? "", into: element, replaces: replaces))
    }

    private func press(
        _ stroke: ComputerStroke, _ arguments: Arguments, hand: ComputerHand<OhmMacComputerScreen>
    ) throws -> String {
        let element = try keyboardTarget(arguments, hand: hand)
        return try Self.json(hand.press(stroke, on: element))
    }

    private func keyboardTarget(
        _ arguments: Arguments, hand: ComputerHand<OhmMacComputerScreen>
    ) throws -> OhmMacComputerScreen.Element? {
        if let ref = arguments["ref"]?.stringValue { return try hand.element(ref) }
        try hand.screen.checkKeyboardWindow()
        return nil
    }

    private func element(
        of window: OhmMacComputerWindow, in hand: ComputerHand<OhmMacComputerScreen>
    ) throws -> OhmMacComputerScreen.Element {
        guard let element = hand.screen.window(id: window.id, filling: window.bounds, title: window.title) else {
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

    /// Resolves a key on the active keyboard layout (required on the main thread by macOS).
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

    private func screenshot(_ arguments: Arguments, agentID: UUID?) async throws -> String {
        guard BrowserSystemPermissionMonitor.isAllowedNow(.screenRecording) else {
            throw BrowserBridgeError.scriptError(
                "Ohm needs Screen Recording access for screenshots. Ask the user to allow Ohm in "
                    + "\(BrowserSystemPermission.screenRecording.settingsPath), then quit and reopen Ohm.")
        }
        let app = try resolve(arguments)
        guard let window = try window(arguments, of: app) ?? OhmMacComputerScreen(app).workingWindow else {
            throw BrowserBridgeError.scriptError("\(app.localizedName ?? "The app") shows no window to capture.")
        }
        try await claimWindow(window, app: app, agentID: agentID)
        attend(to: window, by: agentID)
        let screen = OhmMacComputerScreen(app, targetWindowID: window.id)
        guard let display = screen.displayWindow else { throw BrowserBridgeError.scriptError("That window is gone.") }
        let sides = arguments["region"]?.arrayValue?.compactMap(\.doubleValue)
        let region = sides.map { CGRect(x: $0[0], y: $0[1], width: $0[2], height: $0[3]) }?.intersection(display.bounds)
        do {
            let pictures = try await OhmWindowPictures(display, side: region == nil ? Self.imageSide : .infinity)
            guard let (image, scale) = try await pictures.picture(of: region),
                let current = screen.displayWindow, current.id == display.id, current.pid == display.pid,
                current.bounds == display.bounds,
                let jpeg = NSBitmapImageRep(cgImage: image).representation(
                    using: .jpeg, properties: [.compressionFactor: 0.75])
            else {
                throw BrowserBridgeError.scriptError(
                    "That window doesn't say what in it is secret, so there is no picture of it.")
            }
            return try Self.json(
                ScreenshotReport(
                    base64JPEG: jpeg.base64EncodedString(), width: image.width, height: image.height,
                    windowId: window.id, bounds: ComputerBounds(region ?? display.bounds),
                    pixelsPerPoint: Double(scale)))
        } catch let error as BrowserBridgeError {
            throw error
        } catch {
            throw BrowserBridgeError.scriptError("The window could not be captured: \(error.localizedDescription)")
        }
    }

    // MARK: - Actions - Accessibility

    private static func requireAccessibility() throws {
        guard BrowserSystemPermissionMonitor.isAllowedNow(.accessibility) else {
            throw BrowserBridgeError.scriptError(
                "Ohm needs Accessibility access to use other apps. Ask the user to allow Ohm in "
                    + "\(BrowserSystemPermission.accessibility.settingsPath).")
        }
    }

    // MARK: - Actions - Answers

    private static let answerEncoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return encoder
    }()

    private static func json(_ value: some Encodable) throws -> String {
        String(decoding: try answerEncoder.encode(value), as: UTF8.self)
    }
}
