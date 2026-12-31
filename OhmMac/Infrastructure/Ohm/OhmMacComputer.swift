import AppKit
import ApplicationServices
import Carbon.HIToolbox
import ImageIO
import OSLog
import OhmAgentRuntime
import Synchronization
import UniformTypeIdentifiers

/// Uninvasive driver for other Mac apps.
/// Shape: find the target, ask if a safety rule says so, send once, pause ~2 frames, look once, answer.
final class OhmMacComputer: Sendable {
    // MARK: - Types

    typealias Arguments = [String: JSONValue]

    /// What came of an action. `reason` is what the log says of it, since a note can quote what is on screen.
    private struct ActResult {
        enum Reason: String {
            case quit, noWindow, personActive, badPoint, refGone, secureField, trafficLight, windowBurst, notFocused,
                notFound, unsupported, invalid, eventFailed
        }

        let effect: ComputerEffect
        let note: String?
        let windowID: CGWindowID?
        let reason: Reason?
        /// Whether the app may have changed, as when an action was cut short.
        let hasActed: Bool

        static func sent(_ windowID: CGWindowID, _ note: String? = nil, reason: Reason? = nil) -> Self {
            Self(effect: .sent, note: note, windowID: windowID, reason: reason, hasActed: true)
        }
        static func refused(_ reason: Reason, _ note: String, _ windowID: CGWindowID?, hasActed: Bool = false) -> Self {
            Self(effect: .refused, note: note, windowID: windowID, reason: reason, hasActed: hasActed)
        }
        /// The same, after something was already sent.
        func after(_ acted: Bool) -> Self {
            Self(effect: effect, note: note, windowID: windowID, reason: reason, hasActed: hasActed || acted)
        }
    }

    private struct WindowRead: @unchecked Sendable {
        var window: OhmMacComputerWindow?
        var title: String?
        var nodes: [ComputerNode] = []
        var elements: [AXUIElement] = []
        /// The ones a search found, or all of them.
        var showing: [Int] = []
        var isTruncated = false
        var focused: AXUIElement?
        /// The refs these controls already have, and those of others that are still there.
        var known: [String?] = []
        var held: Set<String> = []
    }

    private struct MsgError: Error { let message: String }

    private struct AppSummary: Encodable {
        let name: String
        let bundleId: String?
        let pid: pid_t
        let isActive: Bool
        init(_ app: NSRunningApplication) {
            (name, bundleId, pid, isActive) = (
                app.localizedName ?? "", app.bundleIdentifier, app.processIdentifier, app.isActive
            )
        }
    }

    private struct WindowSummary: Encodable {
        let windowId: CGWindowID
        let app: String
        let bundleId: String?
        let pid: pid_t
        let title: String?
        let bounds: ComputerBounds
        let onScreen: Bool
        let minimized: Bool
        let hidden: Bool
        let hasSheet: Bool
    }

    private struct WindowKey: Hashable, Sendable {
        let agentID: UUID
        let pid: pid_t
        let windowID: CGWindowID
    }

    /// The control a ref is, and how it was last shown.
    private struct KeptElement: @unchecked Sendable {
        let element: AXUIElement
        let node: ComputerNode
    }

    /// Two references to one control are equal.
    private struct ElementIdentity: Hashable {
        let element: AXUIElement
        static func == (a: Self, b: Self) -> Bool { CFEqual(a.element, b.element) }
        func hash(into hasher: inout Hasher) { hasher.combine(CFHash(element)) }
    }

    private struct State {
        var store = ComputerStateStore()
        var queues: [pid_t: DispatchQueue] = [:]
        var elements: [WindowKey: [String: KeptElement]] = [:]
        var wokePIDs: Set<pid_t> = []
        var eventNumber = 1
        var fronts: [UUID: ComputerFrontHold] = [:]
        /// When Ohm last clicked or typed as the person's own hardware would.
        var postedInFront: ContinuousClock.Instant?
        var burst = ComputerWindowBurst()
    }

    // MARK: - Static Variables

    static let shared = OhmMacComputer()
    static let enabledKey = "ohm.ask.computerUseEnabled"
    private static let defaultChatID = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
    private static let panelService = "com.apple.appkit.xpc.openAndSavePanelService"
    private static let imageSide: CGFloat = 1_280
    /// How many controls of a window keep their refs, before those of older looks are let go.
    private static let keptElements = 8_000
    private static let settlePause: Duration = .milliseconds(32)
    private static let logger = Logger(subsystem: "app.ohm.browser", category: "ComputerUse")
    private static let readAttributes = [
        kAXRoleAttribute, kAXSubroleAttribute, kAXTitleAttribute, kAXDescriptionAttribute,
        kAXPlaceholderValueAttribute, kAXEnabledAttribute,
        kAXPositionAttribute, kAXSizeAttribute, kAXChildrenAttribute,
    ]
    private static let valuelessRoles: Set<String> = [
        "AXWindow", "AXSheet", "AXGroup", "AXButton", "AXScrollArea", "AXSplitGroup", "AXToolbar", "AXTable",
        "AXOutline", "AXList", "AXRow", "AXColumn", "AXCell", "AXImage", "AXMenuBar", "AXMenuBarItem", "AXMenu",
        "AXMenuItem", "AXWebArea", "AXUnknown",
    ]
    private static let textRoles = ComputerTextRole.all
    private static let keyCodes: [String: Int] = [
        "return": kVK_Return, "enter": kVK_Return, "tab": kVK_Tab, "space": kVK_Space, "escape": kVK_Escape,
        "esc": kVK_Escape,
        "backspace": kVK_Delete, "delete": kVK_Delete, "forwarddelete": kVK_ForwardDelete,
        "up": kVK_UpArrow, "down": kVK_DownArrow, "left": kVK_LeftArrow, "right": kVK_RightArrow,
        "arrowup": kVK_UpArrow, "arrowdown": kVK_DownArrow, "arrowleft": kVK_LeftArrow, "arrowright": kVK_RightArrow,
        "home": kVK_Home, "end": kVK_End, "pageup": kVK_PageUp, "pagedown": kVK_PageDown,
        "f1": kVK_F1, "f2": kVK_F2, "f3": kVK_F3, "f4": kVK_F4, "f5": kVK_F5, "f6": kVK_F6,
        "f7": kVK_F7, "f8": kVK_F8, "f9": kVK_F9, "f10": kVK_F10, "f11": kVK_F11, "f12": kVK_F12,
        "a": kVK_ANSI_A, "b": kVK_ANSI_B, "c": kVK_ANSI_C, "d": kVK_ANSI_D, "e": kVK_ANSI_E, "f": kVK_ANSI_F,
        "g": kVK_ANSI_G, "h": kVK_ANSI_H, "i": kVK_ANSI_I, "j": kVK_ANSI_J, "k": kVK_ANSI_K, "l": kVK_ANSI_L,
        "m": kVK_ANSI_M, "n": kVK_ANSI_N, "o": kVK_ANSI_O, "p": kVK_ANSI_P, "q": kVK_ANSI_Q, "r": kVK_ANSI_R,
        "s": kVK_ANSI_S, "t": kVK_ANSI_T, "u": kVK_ANSI_U, "v": kVK_ANSI_V, "w": kVK_ANSI_W, "x": kVK_ANSI_X,
        "y": kVK_ANSI_Y, "z": kVK_ANSI_Z, "0": kVK_ANSI_0, "1": kVK_ANSI_1, "2": kVK_ANSI_2, "3": kVK_ANSI_3,
        "4": kVK_ANSI_4, "5": kVK_ANSI_5, "6": kVK_ANSI_6, "7": kVK_ANSI_7, "8": kVK_ANSI_8, "9": kVK_ANSI_9,
        "-": kVK_ANSI_Minus, "=": kVK_ANSI_Equal, "[": kVK_ANSI_LeftBracket, "]": kVK_ANSI_RightBracket,
        ";": kVK_ANSI_Semicolon, "'": kVK_ANSI_Quote, ",": kVK_ANSI_Comma, ".": kVK_ANSI_Period,
        "/": kVK_ANSI_Slash, "\\": kVK_ANSI_Backslash, "`": kVK_ANSI_Grave,
    ]
    private static let modifierFlags: [String: CGEventFlags] = [
        "command": .maskCommand, "cmd": .maskCommand, "meta": .maskCommand, "shift": .maskShift,
        "option": .maskAlternate, "opt": .maskAlternate, "alt": .maskAlternate,
        "control": .maskControl, "ctrl": .maskControl, "fn": .maskSecondaryFn,
    ]
    private static let pageActions: [ComputerDirection: String] = [
        .up: "AXScrollUpByPage", .down: "AXScrollDownByPage",
        .left: "AXScrollLeftByPage", .right: "AXScrollRightByPage",
    ]
    static var isEnabled: Bool {
        ProcessInfo.processInfo.environment["OHM_ENABLE_COMPUTER_USE"] == "1"
            || (!BrowserLaunchEnvironment.current.requiresIsolation
                && (UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true))
    }

    // MARK: - Variables

    private let state = Mutex(State())

    // MARK: - Initializers

    private init() { AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 1.5) }

    // MARK: - Actions - Entry Points

    func execute(action name: String, arguments: Arguments, agentID: UUID? = nil) async throws -> String {
        let chatID = agentID ?? Self.defaultChatID
        guard let action = BrowserComputerAction(rawValue: name) else {
            throw BrowserBridgeError.unsupportedAction("computer(\(name))")
        }
        return switch action {
        case .windows: try listWindows(arguments)
        case .state: try await readState(arguments, chatID: chatID)
        case .act: try await performAct(arguments, chatID: chatID)
        case .steps: throw BrowserBridgeError.unsupportedAction("computer(steps)")
        }
    }

    func target(of action: BrowserComputerAction, arguments: Arguments, agentID: UUID? = nil) async throws
        -> ComputerTarget?
    {
        guard arguments["app"] != nil || arguments["bundleId"] != nil else { return nil }
        let missing: ComputerPermission? =
            !AXIsProcessTrusted()
            ? .accessibility
            : (action == .state && arguments["picture"]?.boolValue == true && !CGPreflightScreenCaptureAccess())
                ? .screenRecording : nil
        guard let app = try? resolveRunning(arguments) else {
            let (_, target) = try resolveInstalled(arguments)
            return ComputerTarget(app: target.app, protection: target.protection, missing: missing)
        }
        let chatID = agentID ?? Self.defaultChatID
        let names = Self.names(of: app)
        let (presses, pays): ([String], Bool) =
            (missing == nil && action == .act)
            ? await runOnQueue(pid: app.processIdentifier) {
                self.weighAct(arguments, app: app, chatID: chatID)
            } : ([], false)
        return ComputerTarget(
            app: ComputerApp(name: app.localizedName ?? names.first ?? "", bundleID: app.bundleIdentifier ?? ""),
            protection: Self.protection(bundleID: app.bundleIdentifier, names: names),
            missing: missing, presses: presses, pays: pays)
    }

    func raise(_ window: OhmMacComputerWindow, of app: NSRunningApplication) {
        if let ax = axWindowElement(for: window.id, pid: app.processIdentifier) {
            AXUIElementPerformAction(ax, kAXRaiseAction as CFString)
        }
    }

    func removeResources(for pid: pid_t) {
        OhmWindowPictures.removeQueue(for: pid)
        state.withLock { s in
            s.store.removeResources(for: pid)
            s.burst.removeResources(for: pid)
            s.queues.removeValue(forKey: pid)
            s.wokePIDs.remove(pid)
            s.elements = s.elements.filter { $0.key.pid != pid }
        }
    }

    func resetDiffs(chatID: UUID) { state.withLock { $0.store.resetDiffs(chatID: chatID) } }

    // MARK: - Actions - State

    private func readState(_ arguments: Arguments, chatID: UUID) async throws -> String {
        let (app, wasOpened) = try await resolveOrOpen(arguments, allowOpen: arguments["open"]?.boolValue == true)
        let wid = arguments["windowId"]?.intValue.map(CGWindowID.init)
        let (wantPic, wantFull, query) = (
            arguments["picture"]?.boolValue == true, arguments["full"]?.boolValue == true,
            arguments["query"]?.stringValue
        )
        let region = Self.region(from: arguments["region"])
        let waitText = arguments["text"]?.stringValue
        let waitGone = arguments["gone"]?.boolValue == true
        let deadline =
            waitText != nil ? ContinuousClock.now + .seconds(max(0, arguments["seconds"]?.doubleValue ?? 10)) : nil
        let openNote =
            wasOpened ? "opened \(app.localizedName ?? Self.names(of: app).first ?? "app") in background." : nil
        while true {
            let reply = try await captureSnapshot(
                app: app, requestedWindowID: wid, chatID: chatID, markShown: query == nil,
                capturePicture: wantPic, region: region, forceFull: wantFull || waitText != nil, query: query,
                noteOverride: openNote, opened: wasOpened ? true : nil)
            if let waitText, let deadline, ContinuousClock.now < deadline {
                let snap = reply.state.flatMap { id in state.withLock { $0.store.snapshot(id: id) } }
                if (snap?.shows(waitText) ?? false) == waitGone {
                    try await Task.sleep(for: .milliseconds(120))
                    continue
                }
            }
            return Self.encode(reply)
        }
    }

    private func captureSnapshot(
        app: NSRunningApplication, requestedWindowID: CGWindowID?, chatID: UUID,
        markShown: Bool = true, capturePicture: Bool = false, region: CGRect? = nil,
        forceFull: Bool = false, query: String? = nil, noteOverride: String? = nil,
        effect: ComputerEffect? = nil, ok: Bool = true, opened: Bool? = nil, windowBurst: Int? = nil
    ) async throws -> ComputerReply {
        let (pid, appName, bundleID) = (
            app.processIdentifier, app.localizedName ?? Self.names(of: app).first ?? "App", app.bundleIdentifier
        )
        guard !app.isTerminated else {
            removeResources(for: pid)
            return ComputerReply(
                ok: false, effect: .refused, app: appName, bundleId: bundleID, note: "\(appName) quit.")
        }
        let canSpeculativeCapture =
            capturePicture && CGPreflightScreenCaptureAccess() && AXIsProcessTrusted()
        let quickWindow: OhmMacComputerWindow? =
            canSpeculativeCapture
            ? {
                let list = OhmMacComputerWindow.usable(OhmMacComputerWindow.all(of: pid))
                return requestedWindowID.flatMap { id in list.first { $0.id == id } } ?? list.first
            }() : nil
        async let speculativeShot: (image: CGImage, bounds: CGRect, secrets: [CGRect])? = {
            guard let target = quickWindow else { return nil }
            return try? await OhmWindowPictures.captureScanned(
                target, side: OhmWindowPictures.side(Self.imageSide, for: region, in: target.bounds.size))
        }()
        let read = await runOnQueue(pid: pid) {
            self.readWindow(requestedWindowID, of: app, query: query, chatID: chatID)
        }
        let prefetched = await speculativeShot
        guard let window = read.window else {
            return ComputerReply(
                ok: false, effect: .refused, app: appName, bundleId: bundleID, note: "\(appName) has no open window.")
        }
        let title = read.title
        let hasOutline = ComputerSnapshot.hasControls(read.nodes, windowTitle: title)
        var pic: (w: Int?, h: Int?, region: CGRect?, b64: String?, note: String?) = (nil, nil, nil, nil, nil)
        var pictured = window.boundsNow
        if capturePicture || !hasOutline {
            if !CGPreflightScreenCaptureAccess() {
                pic.note = "Screen Recording permission is required for a picture of \(appName)."
            } else if !AXIsProcessTrusted() {
                pic.note = "Accessibility permission is required to redact secrets in a picture of \(appName)."
            } else {
                do {
                    let preSecrets = Self.normalizedSecrets(from: read.nodes, windowBounds: window.boundsNow)
                    let captured: (image: CGImage, region: CGRect?)
                    if let prefetched,
                        let quickWindow,
                        quickWindow.id == window.id,
                        prefetched.bounds == window.boundsNow
                    {
                        // Fields may have moved while the picture was taken, so they are covered where they are now too.
                        let after = await OhmWindowPictures.scanSecrets(in: window, bounds: prefetched.bounds)
                        guard let preSecrets, let after else { throw OhmWindowPictures.Failure.secretFrameUnknown }
                        guard prefetched.bounds == window.boundsNow else {
                            throw OhmWindowPictures.Failure.boundsChanged
                        }
                        pictured = prefetched.bounds
                        captured = try OhmWindowPictures.redactAndCrop(
                            prefetched.image, bounds: prefetched.bounds,
                            secrets: prefetched.secrets + preSecrets + after,
                            region: region)
                    } else {
                        pictured = window.boundsNow
                        let pictures = try await OhmWindowPictures(
                            window, side: OhmWindowPictures.side(Self.imageSide, for: region, in: pictured.size))
                        captured = try await pictures.captureWithReason(
                            of: region, preScannedSecrets: preSecrets,
                            hasPreScan: !read.isTruncated && !read.nodes.isEmpty)
                        guard pictured == window.boundsNow else { throw OhmWindowPictures.Failure.boundsChanged }
                    }
                    if let jpeg = Self.fastJPEG(captured.image) {
                        pic = (
                            captured.image.width, captured.image.height, captured.region, jpeg.base64EncodedString(),
                            nil
                        )
                    } else {
                        pic.note = "Could not encode the picture of \(appName)."
                    }
                } catch { pic.note = error.localizedDescription }
            }
        }
        let shown = pic.region?.offsetBy(dx: pictured.minX, dy: pictured.minY)
        let (snap, diff) = state.withLock { s -> (ComputerSnapshot, String?) in
            let prev = s.store.previous(chatID: chatID, pid: pid, windowID: window.id)
            let snap = s.store.record(
                chatID: chatID, app: appName, bundleID: bundleID, pid: pid, windowID: window.id,
                title: title, bounds: ComputerBounds(pic.w == nil ? window.boundsNow : pictured), rawNodes: read.nodes,
                truncated: read.isTruncated, imageWidth: pic.w, imageHeight: pic.h,
                imageBounds: pic.w == nil ? nil : shown ?? pictured, markShown: markShown,
                showing: read.showing, known: read.known, held: read.held)
            let key = WindowKey(agentID: chatID, pid: pid, windowID: window.id)
            if (s.elements[key]?.count ?? 0) > Self.keptElements { s.elements[key] = nil }
            for (node, index) in zip(snap.nodes, read.showing) {
                s.elements[key, default: [:]][node.ref] = KeptElement(element: read.elements[index], node: node)
            }
            return (snap, (!forceFull && query == nil) ? prev.flatMap { snap.formatDiff(from: $0) } : nil)
        }
        let otherChatInUse = await MainActor.run {
            let busy = OhmUsedApps.shared.inUse(window.id, excluding: chatID)
            OhmUsedApps.shared.attend(to: window, by: chatID)
            return busy
        }
        let notes = [
            noteOverride, pic.note,
            (!hasOutline && pic.w != nil)
                ? "No accessibility controls; use picture x/y with state \(snap.stateID)." : nil,
            window.isUtility
                ? "\(appName) shows no main window. Pass `open: true` on `state` to have it open one." : nil,
            otherChatInUse ? "Another chat is also using windowId \(window.id)." : nil,
        ].compactMap { $0 }
        return ComputerReply(
            ok: ok, effect: effect, state: snap.stateID, app: appName, bundleId: bundleID, windowId: window.id,
            title: snap.title, bounds: snap.bounds,
            focused: focus(read.focused, in: snap, elements: read.showing.map { read.elements[$0] }),
            outline: diff ?? snap.formatOutline(query: query),
            changesOnly: diff != nil, note: notes.isEmpty ? nil : notes.joined(separator: " "),
            imageWidth: pic.w, imageHeight: pic.h, region: pic.region.map(ComputerBounds.init),
            mimeType: pic.b64.map { _ in "image/jpeg" }, base64JPEG: pic.b64, opened: opened, windowBurst: windowBurst)
    }

    private func readWindow(_ requestedID: CGWindowID?, of app: NSRunningApplication, query: String?, chatID: UUID)
        -> WindowRead
    {
        let picked = resolveWindow(of: app, requestedID: requestedID)
        var read = WindowRead(window: picked.window, title: picked.window?.title)
        guard let ax = picked.axElement, read.window != nil else { return read }
        read.title = Self.string(ax, kAXTitleAttribute) ?? read.title
        read.focused = Self.focusedElement(of: app)
        let limits: ComputerOutlineLimits = query == nil ? .look : .search
        var walk = walkTree(of: ax, focused: read.focused, limits: limits)
        if walk.nodes.count <= 4 || walk.hasEmptyPage, wakeLazyTreeIfNeeded(app: app) {
            Thread.sleep(forTimeInterval: 0.12)
            walk = walkTree(of: ax, focused: read.focused, limits: limits)
        }
        (read.nodes, read.elements, read.isTruncated) = (walk.nodes, walk.elements, walk.isTruncated)
        read.showing = ComputerSnapshot.matches(in: walk.nodes, query: query)
        let key = WindowKey(agentID: chatID, pid: app.processIdentifier, windowID: picked.window?.id ?? 0)
        let (kept, lone) = state.withLock { s in
            (s.elements[key] ?? [:], s.store.refs(chatID: chatID, pid: key.pid, windowID: key.windowID))
        }
        let refs = Dictionary(
            kept.map { (ElementIdentity(element: $0.value.element), $0.key) }, uniquingKeysWith: { min($0, $1) })
        read.known = walk.elements.map { refs[ElementIdentity(element: $0)] }
        // A control that is out of the outline but still there keeps its ref from others that look the same.
        for index in read.showing where read.known[index] == nil {
            guard let ref = lone[walk.nodes[index].identity], let element = kept[ref]?.element,
                Self.string(element, kAXRoleAttribute) != nil
            else { continue }
            read.held.insert(ref)
        }
        return read
    }

    /// Names what has the keyboard, by its ref when the outline has it.
    private func focus(_ element: AXUIElement?, in snap: ComputerSnapshot, elements: [AXUIElement]) -> String? {
        guard let element else { return nil }
        if let index = elements.firstIndex(where: { CFEqual($0, element) }), index < snap.nodes.count {
            return snap.nodes[index].focusSummary
        }
        guard let role = Self.string(element, kAXRoleAttribute) else { return nil }
        let node = ComputerNode(
            ref: "", depth: 0, role: role, name: Self.name(of: element), secure: Self.isSecure(element) ? true : nil)
        let elsewhere = OhmMacComputerSPI.windowID(of: element).flatMap { $0 == snap.windowID ? nil : $0 }
        return node.focusSummary + (elsewhere.map { " in windowId \($0)" } ?? "")
    }

    // MARK: - Actions - Act

    private func performAct(_ arguments: Arguments, chatID: UUID) async throws -> String {
        guard let kind = arguments["do"]?.stringValue.flatMap({ BrowserComputerActKind(rawValue: $0.lowercased()) })
        else {
            throw BrowserBridgeError.scriptError(
                "computer act needs `do` of \(BrowserComputerActKind.allCases.map(\.rawValue).joined(separator: ", "))."
            )
        }
        let app = try resolveRunning(arguments)
        let (pid, appName, bundleID) = (
            app.processIdentifier, app.localizedName ?? Self.names(of: app).first ?? "App", app.bundleIdentifier
        )
        let wid = arguments["windowId"]?.intValue.map(CGWindowID.init)
        let allowFront = arguments["front"]?.boolValue == true
        let began = ContinuousClock.now
        func log(_ effect: ComputerEffect, _ reason: ActResult.Reason?, windowID: CGWindowID?) {
            // Never what was typed, a title or anything else on screen.
            let milliseconds = Int((ContinuousClock.now - began) / .milliseconds(1))
            Self.logger.info(
                "act \(kind.rawValue, privacy: .public) app=\(bundleID ?? "?", privacy: .public) window=\(windowID ?? 0, privacy: .public) mode=\(allowFront ? "front" : "background", privacy: .public) ms=\(milliseconds, privacy: .public) effect=\(effect.rawValue, privacy: .public) reason=\(reason?.rawValue ?? "none", privacy: .public)"
            )
        }
        func refuse(
            _ reason: ActResult.Reason, _ msg: String, windowID: CGWindowID? = wid, picture: Bool = false
        ) async throws -> String {
            log(.refused, reason, windowID: windowID)
            return Self.encode(
                try await captureSnapshot(
                    app: app, requestedWindowID: windowID, chatID: chatID, capturePicture: picture,
                    forceFull: true, noteOverride: msg, effect: .refused, ok: false))
        }
        guard !app.isTerminated else {
            removeResources(for: pid)
            return Self.encode(
                ComputerReply(ok: false, effect: .refused, app: appName, bundleId: bundleID, note: "\(appName) quit."))
        }
        if kind == .show {
            let what = arguments["text"]?.stringValue ?? "the requested control"
            return Self.encode(
                ComputerReply(
                    ok: true, effect: .sent, app: appName, bundleId: bundleID,
                    note: "Handed to person: Please click \(what) in \(appName). Turn ends here.", handoff: true))
        }
        if hasLostFront(chatID: chatID) { return try await refuse(.personActive, Self.personLeft) }
        if !allowFront, isPersonActive(in: app) {
            return try await refuse(
                .personActive, "The person is interacting with \(appName). Wait a moment or look again.")
        }
        if let opened = lookForBurst(in: pid, chatID: chatID) {
            return try await refuse(.windowBurst, ComputerWindowBurst.note(opened: opened))
        }

        let (stateID, ref) = (arguments["state"]?.stringValue, arguments["ref"]?.stringValue)
        let (x, y) = (arguments["x"]?.doubleValue, arguments["y"]?.doubleValue)
        var targetWID = windowID(of: arguments, pid: pid, chatID: chatID)
        var screenPt: CGPoint?
        var toPt: CGPoint?

        func validateCoord(_ px: Double, _ py: Double, wid reqWID: CGWindowID?) async -> Result<
            (snapshot: ComputerSnapshot, point: CGPoint), MsgError
        > {
            guard let active = stateID else {
                return .failure(MsgError(message: "Point coordinates require an explicit `state` id from a picture."))
            }
            let live = await runOnQueue(pid: pid) { self.resolveWindow(of: app, requestedID: reqWID).window }
            guard let w = live else { return .failure(MsgError(message: "\(appName) has no open window.")) }
            return state.withLock {
                $0.store.validatePoint(
                    stateID: active, x: px, y: py, liveWindowID: w.id, liveBounds: ComputerBounds(w.boundsNow))
            }.mapError { MsgError(message: $0.localizedDescription) }
        }

        if let x, let y, ref == nil {
            switch await validateCoord(x, y, wid: targetWID) {
            case .success(let (snap, pt)): (screenPt, targetWID) = (pt, snap.windowID)
            case .failure(let err): return try await refuse(.badPoint, err.message, picture: true)
            }
        }
        if kind == .drag, let tx = arguments["toX"]?.doubleValue, let ty = arguments["toY"]?.doubleValue,
            arguments["toRef"] == nil
        {
            switch await validateCoord(tx, ty, wid: targetWID) {
            case .success(let (_, pt)): toPt = pt
            case .failure(let err): return try await refuse(.badPoint, err.message, windowID: targetWID, picture: true)
            }
        }

        let (execWID, execPt, execToPt) = (targetWID, screenPt, toPt)
        let covering = OhmMacComputerWindow.onScreen()
        let windowsBefore = Self.windowIDs(of: pid).count
        let outcome = await runOnQueue(pid: pid) { () -> ActResult in
            guard !app.isTerminated else { return .refused(.quit, "\(appName) quit.", nil) }
            let picked = self.resolveWindow(of: app, requestedID: execWID)
            guard let window = picked.window else {
                return .refused(
                    .noWindow, execWID == nil ? "\(appName) has no open window." : "That window is gone.", nil)
            }
            let el = ref.flatMap {
                self.resolveElement(
                    ref: $0, stateID: stateID, chatID: chatID, app: app, window: window, axWindow: picked.axElement)
            }
            if let ref, el == nil {
                return .refused(.refGone, "Ref \(ref) is gone or ambiguous after the window changed.", window.id)
            }
            if let el, Self.isSecure(el) {
                return .refused(
                    .secureField, "Password fields cannot be read or modified by computer use.", window.id)
            }
            // Brings the app forward only once something has to be sent that way.
            let front = {
                allowFront ? self.bringForward(window, of: app, chatID: chatID) : ComputerFrontHold.Place.behind
            }
            return switch kind {
            case .click:
                self.doClick(
                    el: el, point: execPt, arguments: arguments, window: window, axWindow: picked.axElement, app: app,
                    front: front)
            case .type:
                self.doType(
                    el: el, arguments: arguments, window: window, axWindow: picked.axElement, app: app, front: front)
            case .key:
                self.doKey(arguments: arguments, window: window, axWindow: picked.axElement, app: app, front: front)
            case .set: self.doSet(el: el, arguments: arguments, window: window)
            case .select: self.doSelect(el: el, arguments: arguments, window: window)
            case .scroll: self.doScroll(el: el, arguments: arguments, window: window, axWindow: picked.axElement)
            case .drag:
                self.doDrag(
                    fromEl: el, fromPoint: execPt, toPoint: execToPt, arguments: arguments, window: window,
                    axWindow: picked.axElement, front: front)
            case .menu: self.doMenu(arguments: arguments, app: app, windowID: window.id)
            case .show: .sent(window.id)
            }
        }
        if outcome.hasActed {
            state.withLock { $0.store.invalidatePictures(for: pid, windowID: outcome.windowID) }
            try? await Task.sleep(for: Self.settlePause)
        }
        if arguments["keepFront"]?.boolValue != true { await releaseFront(agentID: chatID) }
        guard !app.isTerminated else {
            log(outcome.effect, .quit, windowID: outcome.windowID)
            removeResources(for: pid)
            return Self.encode(
                ComputerReply(
                    ok: false, effect: .refused, app: appName, bundleId: bundleID, note: "\(appName) quit while acting."
                ))
        }
        if !allowFront, outcome.hasActed { await uncover(covering, from: outcome.windowID) }
        try Task.checkCancellation()
        // Where one window opens, more may be on their way.
        if outcome.hasActed, Self.windowIDs(of: pid).count > windowsBefore {
            try await Task.sleep(for: .milliseconds(150))
        }
        let opened = outcome.hasActed ? lookForBurst(in: pid, chatID: chatID) : nil
        log(outcome.effect, opened == nil ? outcome.reason : .windowBurst, windowID: outcome.windowID)
        let notes = [outcome.note, opened.map(ComputerWindowBurst.note)].compactMap(\.self)
        return Self.encode(
            try await captureSnapshot(
                app: app, requestedWindowID: outcome.windowID ?? targetWID, chatID: chatID,
                capturePicture: outcome.effect == .refused && x != nil, forceFull: outcome.effect == .refused,
                noteOverride: notes.isEmpty ? nil : notes.joined(separator: " "), effect: outcome.effect,
                ok: outcome.effect != .refused, windowBurst: opened))
    }

    // MARK: - Actions - Front

    private static let personLeft =
        "The person switched to another app, so nothing more was sent. Ask before taking the front again."

    /// Brings `window` to the front and waits until macOS says it is there, since asking returns before it happens. The
    /// first call notes what to give the front back to. One the person has left since isn't brought back.
    private func bringForward(_ window: OhmMacComputerWindow, of app: NSRunningApplication, chatID: UUID)
        -> ComputerFrontHold.Place
    {
        let place = { () -> ComputerFrontHold.Place in
            let front = OhmMacComputerSPI.frontApp?.processIdentifier
            return self.state.withLock { s in
                var hold =
                    s.fronts[chatID]
                    ?? ComputerFrontHold(pid: window.pid, previous: front, pointer: CGEvent(source: nil)?.location)
                let place = hold.place(front: front)
                s.fronts[chatID] = place == .lost ? nil : hold
                return place
            }
        }
        let now = place()
        guard now == .behind else { return now }
        app.activate()
        _ = Self.set(AXUIElementCreateApplication(window.pid), kAXFrontmostAttribute, kCFBooleanTrue)
        raise(window, of: app)
        guard Self.wait(for: .milliseconds(200), until: { place() == .front }) else { return .behind }
        // The app learns that it is active a little after the window server does.
        Thread.sleep(forTimeInterval: 0.03)
        return .front
    }

    /// Whether the person left the app this chat had brought to the front, which ends the chat's hold on it.
    private func hasLostFront(chatID: UUID) -> Bool {
        let front = OhmMacComputerSPI.frontApp?.processIdentifier
        return state.withLock { s in
            guard s.fronts[chatID]?.place(front: front) == .lost else { return false }
            s.fronts[chatID] = nil
            return true
        }
    }

    /// Gives the front back to the app that had it, unless the person has gone elsewhere since.
    func releaseFront(agentID: UUID? = nil) async {
        let chatID = agentID ?? Self.defaultChatID
        guard state.withLock({ $0.fronts[chatID] }) != nil else { return }
        // What was posted last still has to reach the app.
        try? await Task.sleep(for: .milliseconds(60))
        guard !hasLostFront(chatID: chatID), let hold = state.withLock({ $0.fronts.removeValue(forKey: chatID) }),
            OhmMacComputerSPI.frontApp?.processIdentifier == hold.pid
        else { return }
        if let pointer = hold.pointerToRestore(from: CGEvent(source: nil)?.location) {
            CGWarpMouseCursorPosition(pointer)
        }
        guard let pid = hold.previous, pid != hold.pid, let previous = NSRunningApplication(processIdentifier: pid),
            !previous.isTerminated
        else { return }
        previous.activate()
        _ = Self.set(AXUIElementCreateApplication(pid), kAXFrontmostAttribute, kCFBooleanTrue)
    }

    /// AppKit brings a clicked window up even from behind, so the window the person had over it goes back on top.
    private func uncover(_ before: [OhmMacComputerWindow], from target: CGWindowID?) async {
        guard let front = OhmMacComputerSPI.frontApp, let target,
            let top = before.first(where: { $0.pid == front.processIdentifier && $0.layer == 0 && !$0.isPointer }),
            top.id != target
        else { return }
        func isOver(_ windows: [OhmMacComputerWindow]) -> Bool {
            guard let mine = windows.firstIndex(where: { $0.id == target }),
                let theirs = windows.firstIndex(where: { $0.id == top.id })
            else { return false }
            return mine < theirs
        }
        guard !isOver(before), isOver(OhmMacComputerWindow.onScreen()) else { return }
        if front.processIdentifier == getpid() {
            await MainActor.run { NSApp.window(withWindowNumber: Int(top.id))?.orderFront(nil) }
        } else {
            await runOnQueue(pid: front.processIdentifier) { self.raise(top, of: front) }
        }
    }

    private func lookForBurst(in pid: pid_t, chatID: UUID) -> Int? {
        let windows = Self.windowIDs(of: pid)
        return state.withLock { $0.burst.look(chatID: chatID, pid: pid, windows: windows) }
    }

    private static func windowIDs(of pid: pid_t) -> Set<CGWindowID> {
        Set(OhmMacComputerWindow.all(of: pid).filter { !$0.isUtility }.map(\.id))
    }

    private static func wait(for limit: Duration, until isDone: () -> Bool) -> Bool {
        let deadline = ContinuousClock.now + limit
        while !isDone() {
            guard ContinuousClock.now < deadline else { return false }
            Thread.sleep(forTimeInterval: 0.01)
        }
        return true
    }

    // MARK: - Actions - Controls (send once, no retry ladders)

    private func doClick(
        el: AXUIElement?, point: CGPoint?, arguments: Arguments, window: OhmMacComputerWindow, axWindow: AXUIElement?,
        app: NSRunningApplication, front: () -> ComputerFrontHold.Place
    ) -> ActResult {
        let isRight = arguments["button"]?.stringValue == "right"
        let count = min(max(arguments["count"]?.intValue ?? 1, 1), 3)
        let flags = Self.eventFlags(from: arguments["modifiers"])
        if let el, flags.isEmpty {
            let role = Self.string(el, kAXRoleAttribute) ?? ""
            if isRight, AXUIElementPerformAction(el, kAXShowMenuAction as CFString) == .success {
                return .sent(window.id)
            }
            if count == 2, AXUIElementPerformAction(el, "AXOpen" as CFString) == .success { return .sent(window.id) }
            if count == 1, !isRight {
                if Self.textRoles.contains(role) {
                    return focus(el, in: window, axWindow: axWindow, app: app, front: front).problem
                        ?? .sent(window.id)
                }
                if AXUIElementPerformAction(el, kAXPressAction as CFString) == .success
                    || AXUIElementPerformAction(el, kAXPickAction as CFString) == .success
                    || (role == kAXRowRole && Self.set(el, kAXSelectedAttribute, kCFBooleanTrue))
                {
                    return .sent(window.id)
                }
            }
        }
        guard let clickPt = point ?? el.flatMap(Self.center(of:)) else {
            return .refused(.badPoint, "No point or element frame available to click.", window.id)
        }
        return click(
            at: clickPt, in: window, axWindow: axWindow, isRight: isRight, count: count, flags: flags, front: front)
    }

    private func click(
        at point: CGPoint, in window: OhmMacComputerWindow, axWindow: AXUIElement?, isRight: Bool = false,
        count: Int = 1, flags: CGEventFlags = [], front: () -> ComputerFrontHold.Place
    ) -> ActResult {
        let place = front()
        guard place != .lost else { return .refused(.personActive, Self.personLeft, window.id) }
        let isFront = place == .front && window.isInSight(at: point)
        if !isFront {
            if isTrafficLight(at: point, in: window, axWindow: axWindow) {
                return .refused(
                    .trafficLight, "Refused to click the window's close, minimize or zoom buttons in the background.",
                    window.id)
            }
            makeKey(window)
        }
        for c in 1...count {
            guard
                postMouse(
                    isRight ? .rightMouseDown : .leftMouseDown, at: point, in: window, flags: flags, count: c,
                    pressure: 1, front: isFront),
                postMouse(
                    isRight ? .rightMouseUp : .leftMouseUp, at: point, in: window, flags: flags, count: c, pressure: 0,
                    front: isFront)
            else {
                return isFront
                    ? .refused(.personActive, Self.personLeft, window.id, hasActed: c > 1)
                    : .refused(.eventFailed, "macOS refused to create the mouse event.", window.id)
            }
        }
        return .sent(window.id)
    }

    private func doType(
        el: AXUIElement?, arguments: Arguments, window: OhmMacComputerWindow, axWindow: AXUIElement?,
        app: NSRunningApplication, front: () -> ComputerFrontHold.Place
    ) -> ActResult {
        guard let text = arguments["text"]?.stringValue else {
            return .refused(.invalid, "`type` needs `text`.", window.id)
        }
        let replace = arguments["replace"]?.boolValue == true
        let field = el.flatMap(Self.field(for:))
        guard el == nil || field != nil else {
            return .refused(
                .unsupported,
                "Nothing was typed, because that control isn't a text field. Without `ref`, `type` goes to what has the keyboard.",
                window.id)
        }
        if let field {
            if Self.isInSecureField(field) {
                return .refused(.secureField, "Cannot type into a password field.", window.id)
            }
            if replace, !text.contains(where: { $0.isNewline || $0 == "\t" }),
                Self.set(field, kAXValueAttribute, text as CFTypeRef), Self.string(field, kAXValueAttribute) == text
            {
                _ = Self.set(field, kAXFocusedAttribute, kCFBooleanTrue)
                return .sent(window.id)
            }
        }
        let place = front()
        guard place != .lost else { return .refused(.personActive, Self.personLeft, window.id) }
        let isFront = place == .front
        if !isFront { primeKeyboard(for: Self.focusedElement(of: app), in: window, axWindow: axWindow) }
        let focusing = field.map { focus($0, in: window, axWindow: axWindow, app: app, front: front) }
        if let problem = focusing?.problem, problem.reason == .personActive { return problem }
        // Last of all, since coming to the front and becoming key can both move the focus.
        if let refusal = keyboardRefusal(
            for: field, needsField: replace, in: window, axWindow: axWindow, app: app)
        {
            return refusal.after(focusing?.hasClicked == true)
        }
        let wentElsewhere = ActResult.refused(
            .personActive, "Stopped typing because the person switched to another app.", window.id, hasActed: true)
        if replace {
            guard let target = field ?? Self.focusedElement(of: app).flatMap(Self.field(around:)),
                !Self.isInSecureField(target),
                selectAll(in: target, of: window, front: isFront)
            else {
                return .refused(
                    .unsupported, "Nothing was replaced, because the field's text couldn't be selected.", window.id,
                    hasActed: true)
            }
            guard !text.isEmpty || postKeyCode(UInt16(kVK_Delete), flags: [], to: window.pid, front: isFront)
            else { return wentElsewhere }
        }
        var buf = ""
        let length = text.count
        for (index, ch) in text.enumerated() {
            guard ch.isNewline || ch == "\t" else {
                buf.append(ch)
                continue
            }
            guard postUnicode(buf, to: window.pid, front: isFront),
                postKeyCode(UInt16(ch == "\t" ? kVK_Tab : kVK_Return), flags: [], to: window.pid, front: isFront)
            else { return wentElsewhere }
            buf = ""
            guard index < length - 1 else { break }
            // The key has to take effect before what it did to the focus can be seen.
            Thread.sleep(forTimeInterval: 0.02)
            let isStillHere = Self.wait(for: .milliseconds(120)) {
                hasKeyboard(window, axWindow: axWindow, focused: Self.focusedElement(of: app), app: app) == true
            }
            if let focused = Self.focusedElement(of: app), Self.isInSecureField(focused) {
                return .sent(
                    window.id, "Stopped after navigation because focus moved to a password field.",
                    reason: .secureField)
            }
            guard isStillHere else {
                return .sent(
                    window.id, "Stopped after navigation because the window no longer has the keyboard.",
                    reason: .notFocused)
            }
        }
        return postUnicode(buf, to: window.pid, front: isFront) ? .sent(window.id) : wentElsewhere
    }

    /// Selects all the text in `field` and answers whether it is. Not every app takes ⌘A from behind as the command.
    private func selectAll(in field: AXUIElement, of window: OhmMacComputerWindow, front: Bool) -> Bool {
        func text() -> ComputerFieldText {
            var range = CFRange()
            let selected = Self.attribute(field, kAXSelectedTextRangeAttribute).flatMap { value -> Int? in
                guard CFGetTypeID(value) == AXValueGetTypeID(), AXValueGetValue(value as! AXValue, .cfRange, &range)
                else { return nil }
                return range.length
            }
            return ComputerFieldText(
                count: (Self.attribute(field, kAXNumberOfCharactersAttribute) as? NSNumber)?.intValue,
                value: Self.string(field, kAXValueAttribute), selected: selected)
        }
        let now = text()
        if now.isAllSelected == true { return true }
        var all = CFRange(location: 0, length: now.length ?? 0)
        if all.length > 0, let value = AXValueCreate(.cfRange, &all),
            Self.set(field, kAXSelectedTextRangeAttribute, value),
            Self.wait(for: .milliseconds(100), until: { text().isAllSelected == true })
        {
            return true
        }
        guard postKeyCode(UInt16(kVK_ANSI_A), flags: .maskCommand, to: window.pid, front: front) else { return false }
        return Self.wait(for: .milliseconds(150), until: { text().isAllSelected == true })
            || (front && text().isAllSelected == nil)
    }

    private func doKey(
        arguments: Arguments, window: OhmMacComputerWindow, axWindow: AXUIElement?, app: NSRunningApplication,
        front: () -> ComputerFrontHold.Place
    ) -> ActResult {
        guard let raw = arguments["key"]?.stringValue else {
            return .refused(.invalid, "`key` needs `key`.", window.id)
        }
        guard let code = Self.keyCodes[raw.lowercased()] else {
            return .refused(.invalid, "Unknown key `\(raw)`.", window.id)
        }
        let place = front()
        guard place != .lost else { return .refused(.personActive, Self.personLeft, window.id) }
        let isFront = place == .front
        if !isFront { primeKeyboard(for: Self.focusedElement(of: app), in: window, axWindow: axWindow) }
        if let refusal = keyboardRefusal(for: nil, needsField: false, in: window, axWindow: axWindow, app: app) {
            return refusal
        }
        return postKeyCode(
            UInt16(code), flags: Self.eventFlags(from: arguments["modifiers"]), to: window.pid, front: isFront)
            ? .sent(window.id)
            : .refused(.personActive, "Another app came to the front first, so the key was not pressed.", window.id)
    }

    /// Gives `el` the keyboard, by asking for it and then by clicking it. No problem means it has it.
    private func focus(
        _ el: AXUIElement, in window: OhmMacComputerWindow, axWindow: AXUIElement?, app: NSRunningApplication,
        front: () -> ComputerFrontHold.Place
    ) -> (problem: ActResult?, hasClicked: Bool) {
        if Self.hasFocus(el, in: app) == true { return (nil, false) }
        if Self.set(el, kAXFocusedAttribute, kCFBooleanTrue),
            Self.wait(for: .milliseconds(60), until: { Self.hasFocus(el, in: app) == true })
        {
            return (nil, false)
        }
        guard let center = Self.center(of: el), Self.takesClick(el, at: center, in: app) else {
            let note = "That field didn't take the keyboard, and it isn't clear that a click would reach it."
            return (.refused(.notFocused, note, window.id), false)
        }
        let clicked = click(at: center, in: window, axWindow: axWindow, front: front)
        guard clicked.effect == .sent else { return (clicked, clicked.hasActed) }
        let hasFocus = Self.wait(for: .milliseconds(200), until: { Self.hasFocus(el, in: app) == true })
        let note = "Couldn't tell that the keyboard focus moved to that field."
        return (hasFocus ? nil : .sent(window.id, note, reason: .notFocused), true)
    }

    /// Why keys must not be sent now, once the app had a moment to settle: they have to reach `field` when one is given,
    /// `window` in any case, and never a password field.
    private func keyboardRefusal(
        for field: AXUIElement?, needsField: Bool, in window: OhmMacComputerWindow, axWindow: AXUIElement?,
        app: NSRunningApplication
    ) -> ActResult? {
        func problem() -> ActResult? {
            let focused = Self.focusedElement(of: app)
            if let focused, Self.isInSecureField(focused) {
                return .refused(.secureField, "Focused field is a password field.", window.id)
            }
            if let field, Self.hasFocus(field, in: app) != true {
                return .refused(
                    .notFocused, "Nothing was typed, because the keyboard focus isn't known to be in that field.",
                    window.id)
            }
            if needsField, field == nil, focused.flatMap(Self.field(around:)) == nil {
                return .refused(
                    .notFocused, "Nothing was replaced, because no text field has the keyboard focus.", window.id)
            }
            if hasKeyboard(window, axWindow: axWindow, focused: focused, app: app) != true {
                return .refused(
                    .notFocused, "Nothing was sent, because that window isn't known to have the keyboard.", window.id)
            }
            return nil
        }
        if Self.wait(for: .milliseconds(120), until: { problem() == nil }) { return nil }
        // The app came forward with another of its windows, or put the focus back where it was.
        if let axWindow { _ = Self.set(axWindow, kAXMainAttribute, kCFBooleanTrue) }
        if let field { _ = Self.set(field, kAXFocusedAttribute, kCFBooleanTrue) }
        return Self.wait(for: .milliseconds(120), until: { problem() == nil }) ? nil : problem()
    }

    /// Whether keys sent to the app reach `window`, or a sheet or popover of it. Nil when the app doesn't say.
    private func hasKeyboard(
        _ window: OhmMacComputerWindow, axWindow: AXUIElement?, focused: AXUIElement?, app: NSRunningApplication
    ) -> Bool? {
        func isIn(_ element: AXUIElement) -> Bool? {
            if OhmMacComputerSPI.windowID(of: element) == window.id { return true }
            var above: AXUIElement? = element
            for _ in 0..<64 {
                guard let current = above else { return nil }
                if let axWindow, CFEqual(current, axWindow) { return true }
                if Self.string(current, kAXRoleAttribute) == kAXWindowRole {
                    return OhmMacComputerSPI.windowID(of: current).map { $0 == window.id }
                        ?? (axWindow == nil ? nil : false)
                }
                above = Self.element(current, kAXParentAttribute)
            }
            return nil
        }
        if let focused, let answer = isIn(focused) { return answer }
        let focusedWindow = Self.element(
            AXUIElementCreateApplication(app.processIdentifier), kAXFocusedWindowAttribute)
        if let answer = focusedWindow.flatMap(isIn) { return answer }
        // Keys have nowhere else to go in an app with this one window.
        return OhmMacComputerWindow.onScreen().filter { $0.pid == window.pid }.map(\.id) == [window.id] ? true : nil
    }

    /// The text field typing at `el` is meant for. One for a password counts, for typing in it to be refused.
    private static func field(for el: AXUIElement) -> AXUIElement? {
        ComputerTypingField(
            for: el, role: { string($0, kAXRoleAttribute) }, isEditable: { isEditable($0) || isSecure($0) },
            parent: { element($0, kAXParentAttribute) }, children: { elements($0, kAXChildrenAttribute) }
        ).element
    }

    /// Whether a click at `point` would reach `field`, by what the app says is there.
    private static func takesClick(_ field: AXUIElement, at point: CGPoint, in app: NSRunningApplication) -> Bool {
        var hit: AXUIElement?
        guard
            AXUIElementCopyElementAtPosition(
                AXUIElementCreateApplication(app.processIdentifier), Float(point.x), Float(point.y), &hit) == .success,
            let hit
        else { return false }
        return ComputerTypingField.takesClick(
            on: hit, for: field, isSame: { CFEqual($0, $1) }, role: { string($0, kAXRoleAttribute) },
            isEditable: isEditable, isPressable: { actions(of: $0).contains(kAXPressAction) },
            parent: { element($0, kAXParentAttribute) })
    }

    /// An element and what it is in, from the inside out.
    private static func lineage(of el: AXUIElement) -> some Sequence<AXUIElement> {
        sequence(first: el) { element($0, kAXParentAttribute) }.prefix(24)
    }

    /// The text field `el` is, or is an inert part of. One for a password counts, for typing in it to be refused.
    private static func field(around el: AXUIElement) -> AXUIElement? {
        ComputerTypingField.around(
            el, role: { string($0, kAXRoleAttribute) }, isEditable: { isEditable($0) || isSecure($0) },
            parent: { element($0, kAXParentAttribute) })
    }

    private static func isInSecureField(_ el: AXUIElement) -> Bool {
        ComputerTypingField.isSecured(
            el, role: { string($0, kAXRoleAttribute) }, isSecure: isSecure, parent: { element($0, kAXParentAttribute) })
    }

    /// Whether `el`, something in it, or the text field it is part of has the keyboard. Nil when the app doesn't say.
    private static func hasFocus(_ el: AXUIElement, in app: NSRunningApplication) -> Bool? {
        guard let focused = focusedElement(of: app) else { return nil }
        // Keys at a button in the field press it.
        for current in lineage(of: focused) {
            if CFEqual(current, el) { return true }
            if ComputerPressRole.contains(string(current, kAXRoleAttribute)) { return false }
        }
        return isEditable(focused) && lineage(of: el).contains { CFEqual($0, focused) }
    }

    private func doSet(el: AXUIElement?, arguments: Arguments, window: OhmMacComputerWindow) -> ActResult {
        guard let el, let value = arguments["text"]?.stringValue else {
            return .refused(.invalid, "`set` needs `ref` and `text`.", window.id)
        }
        if Self.isInSecureField(el) { return .refused(.secureField, "Cannot set a password field.", window.id) }
        let lower = value.lowercased().trimmingCharacters(in: .whitespaces)
        let actions = Self.actions(of: el)
        let offersPress = actions.contains(kAXPressAction)
        let rawVal = Self.attribute(el, kAXValueAttribute)
        let settable = Self.isSettable(el, kAXValueAttribute)
        // One rule: press what offers a press, set what only takes a value.
        if let wantOn = ["on": true, "true": true, "yes": true, "off": false, "false": false, "no": false][lower] {
            if offersPress {
                let currentOn = (rawVal as? NSNumber).map { $0.doubleValue != 0 }
                if currentOn == wantOn || AXUIElementPerformAction(el, kAXPressAction as CFString) == .success {
                    return .sent(window.id)
                }
            }
            if settable, Self.set(el, kAXValueAttribute, (wantOn ? 1 : 0) as NSNumber) {
                return .sent(window.id)
            }
            return .refused(.unsupported, "Control does not accept `\(value)`.", window.id)
        }
        if let n = Double(value), !(rawVal is String) {
            if settable, Self.set(el, kAXValueAttribute, n as NSNumber) { return .sent(window.id) }
            if actions.contains(kAXIncrementAction) || actions.contains(kAXDecrementAction),
                let start = (rawVal as? NSNumber)?.doubleValue
            {
                var current = start
                for _ in 0..<40 where current != n {
                    let act = current < n ? kAXIncrementAction : kAXDecrementAction
                    guard actions.contains(act), AXUIElementPerformAction(el, act as CFString) == .success else {
                        break
                    }
                    Thread.sleep(forTimeInterval: 0.02)
                    let next = (Self.attribute(el, kAXValueAttribute) as? NSNumber)?.doubleValue ?? current
                    if next == current || (next > n) != (current > n) {
                        current = next
                        break
                    }
                    current = next
                }
                return (current != start || start == n)
                    ? .sent(window.id) : .refused(.unsupported, "Control did not step to `\(value)`.", window.id)
            }
        }
        if settable, Self.set(el, kAXValueAttribute, value as CFTypeRef) { return .sent(window.id) }
        if offersPress {
            guard AXUIElementPerformAction(el, kAXPressAction as CFString) == .success else {
                return .refused(.unsupported, "Control did not open.", window.id)
            }
            for _ in 0..<20 {
                Thread.sleep(forTimeInterval: 0.025)
                let menus = Self.elements(el, kAXChildrenAttribute).filter {
                    Self.string($0, kAXRoleAttribute) == kAXMenuRole
                }
                let items = menus.flatMap { Self.elements($0, kAXChildrenAttribute) }
                guard !items.isEmpty else { continue }
                if let item = items.first(where: { Self.titleMatches(Self.string($0, kAXTitleAttribute), value) }),
                    AXUIElementPerformAction(item, kAXPickAction as CFString) == .success
                        || AXUIElementPerformAction(item, kAXPressAction as CFString) == .success
                {
                    for menu in menus { AXUIElementPerformAction(menu, kAXCancelAction as CFString) }
                    return .sent(window.id)
                }
                let names = items.compactMap { Self.string($0, kAXTitleAttribute) }.filter { !$0.isEmpty }
                for menu in menus { AXUIElementPerformAction(menu, kAXCancelAction as CFString) }
                return .refused(
                    .notFound, "No menu item titled `\(value)`. Offers: \(names.joined(separator: ", ")).", window.id
                )
            }
            return .sent(window.id)
        }
        return .refused(.unsupported, "Control does not accept `set`.", window.id)
    }

    private func doSelect(el: AXUIElement?, arguments: Arguments, window: OhmMacComputerWindow) -> ActResult {
        guard let el else { return .refused(.invalid, "`select` needs `ref`.", window.id) }
        if Self.isInSecureField(el) {
            return .refused(.secureField, "Cannot select text in a password field.", window.id)
        }
        if let text = arguments["text"]?.stringValue {
            guard let full = Self.string(el, kAXValueAttribute), let range = full.range(of: text) else {
                return .refused(.notFound, "Text `\(text)` not found in control.", window.id)
            }
            var nsRange = NSRange(range, in: full)
            guard let val = AXValueCreate(.cfRange, &nsRange), Self.set(el, kAXSelectedTextRangeAttribute, val) else {
                return .refused(.unsupported, "Could not set selection range.", window.id)
            }
            return .sent(window.id)
        }
        return Self.set(el, kAXSelectedAttribute, kCFBooleanTrue)
            ? .sent(window.id) : .refused(.unsupported, "Control cannot be selected.", window.id)
    }

    private func doScroll(
        el: AXUIElement?, arguments: Arguments, window: OhmMacComputerWindow, axWindow: AXUIElement?
    ) -> ActResult {
        guard let dir = arguments["direction"]?.stringValue.flatMap({ ComputerDirection(rawValue: $0.lowercased()) })
        else {
            if let el, AXUIElementPerformAction(el, "AXScrollToVisible" as CFString) == .success {
                return .sent(window.id)
            }
            return .refused(.invalid, "`scroll` needs `direction` or a `ref`.", window.id)
        }
        let pages = max(1, min(arguments["pages"]?.intValue ?? 1, 20))
        if dir == .top || dir == .bottom, let start = el ?? axWindow, let area = Self.scrollArea(around: start),
            let bar = Self.element(area, kAXVerticalScrollBarAttribute),
            Self.set(bar, kAXValueAttribute, (dir == .top ? 0 : 1) as NSNumber)
        {
            return .sent(window.id)
        }
        // WebKit answers that it scrolled a page when it can't, so only what offers to is asked.
        if let action = Self.pageActions[dir], let start = el ?? axWindow,
            let target = [start, Self.scrollArea(around: start)].compactMap(\.self)
                .first(where: { Self.actions(of: $0).contains(action) })
        {
            var scrolled = false
            for _ in 0..<pages {
                if AXUIElementPerformAction(target, action as CFString) == .success { scrolled = true }
            }
            if scrolled { return .sent(window.id) }
        }
        let bounds = el.flatMap(Self.frame(of:)) ?? window.boundsNow
        let dy: Int32 =
            (dir == .down || dir == .bottom)
            ? -Int32(pages * 180) : ((dir == .up || dir == .top) ? Int32(pages * 180) : 0)
        let dx: Int32 = dir == .right ? -Int32(pages * 180) : (dir == .left ? Int32(pages * 180) : 0)
        if let ev = CGEvent(
            scrollWheelEvent2Source: CGEventSource(stateID: .privateState), units: .pixel, wheelCount: 2, wheel1: dy,
            wheel2: dx, wheel3: 0)
        {
            let frame = window.boundsNow
            let place = bounds.intersection(frame).isNull ? frame : bounds.intersection(frame)
            let isAimed = window.aim(
                ev, at: CGPoint(x: place.midX - frame.minX, y: place.midY - frame.minY), bounds: frame)
            ev.postToPid(window.pid)
            return isAimed
                ? .sent(window.id)
                : .refused(
                    .eventFailed,
                    "This version of macOS doesn't let a scroll be aimed at a window, so it may not have moved.",
                    window.id, hasActed: true)
        }
        return .refused(.eventFailed, "Could not post scroll event.", window.id)
    }

    private func doDrag(
        fromEl: AXUIElement?, fromPoint: CGPoint?, toPoint: CGPoint?, arguments: Arguments,
        window: OhmMacComputerWindow, axWindow: AXUIElement?, front: () -> ComputerFrontHold.Place
    ) -> ActResult {
        guard let start = fromPoint ?? fromEl.flatMap(Self.center(of:)), let end = toPoint else {
            return .refused(.badPoint, "`drag` needs start and end points from a picture.", window.id)
        }
        let place = front()
        guard place != .lost else { return .refused(.personActive, Self.personLeft, window.id) }
        let isFront = place == .front && window.isInSight(at: start)
        if !isFront {
            if [start, end].contains(where: { isTrafficLight(at: $0, in: window, axWindow: axWindow) }) {
                return .refused(
                    .trafficLight, "Refused to drag over the window's close, minimize or zoom buttons.", window.id)
            }
            makeKey(window)
        }
        let flags = Self.eventFlags(from: arguments["modifiers"])
        guard
            postMouse(.leftMouseDown, at: start, in: window, flags: flags, count: 1, pressure: 1, front: isFront)
        else {
            return isFront
                ? .refused(.personActive, Self.personLeft, window.id)
                : .refused(.eventFailed, "macOS refused drag start.", window.id)
        }
        for i in 1...8 {
            let t = CGFloat(i) / 8
            let p = CGPoint(x: start.x + (end.x - start.x) * t, y: start.y + (end.y - start.y) * t)
            _ = postMouse(.leftMouseDragged, at: p, in: window, flags: flags, count: 1, pressure: 1, front: isFront)
        }
        _ = postMouse(.leftMouseUp, at: end, in: window, flags: flags, count: 1, pressure: 0, front: isFront)
        return .sent(window.id)
    }

    private func doMenu(arguments: Arguments, app: NSRunningApplication, windowID: CGWindowID) -> ActResult {
        let path = arguments["path"]?.arrayValue?.compactMap(\.stringValue) ?? []
        guard !path.isEmpty,
            let bar = Self.element(AXUIElementCreateApplication(app.processIdentifier), kAXMenuBarAttribute)
        else { return .refused(.invalid, "`menu` needs `path` and a menu bar.", windowID) }
        var current = bar
        for (i, seg) in path.enumerated() {
            let items = Self.elements(current, kAXChildrenAttribute)
            guard let match = items.first(where: { Self.titleMatches(Self.string($0, kAXTitleAttribute), seg) })
            else {
                return .refused(
                    .notFound,
                    Self.missingMenuItem(
                        path, at: i, available: items.compactMap { Self.string($0, kAXTitleAttribute) }), windowID)
            }
            if i == path.count - 1 {
                if (Self.attribute(match, kAXEnabledAttribute) as? NSNumber)?.boolValue == false {
                    return .refused(.unsupported, "Menu item `\(seg)` is turned off right now.", windowID)
                }
                return AXUIElementPerformAction(match, kAXPressAction as CFString) == .success
                    ? .sent(windowID) : .refused(.unsupported, "Menu item refused press.", windowID)
            }
            current =
                Self.elements(match, kAXChildrenAttribute).first { Self.string($0, kAXRoleAttribute) == kAXMenuRole }
                ?? match
        }
        return .refused(.invalid, "Menu path empty.", windowID)
    }

    /// Says what the menu does have, so the next try isn't a guess.
    static func missingMenuItem(_ path: [String], at index: Int, available: [String]) -> String {
        let titles = available.filter { !$0.isEmpty }
        let place = index == 0 ? "the menu bar" : "`\(path[..<index].joined(separator: " > "))`"
        return "Menu item `\(path[index])` not found in \(place). "
            + (titles.isEmpty ? "It has no items." : "Available: \(titles.prefix(60).joined(separator: ", ")).")
    }

    // MARK: - Actions - App, Window & Tree

    private func listWindows(_ arguments: Arguments) throws -> String {
        if arguments["app"] == nil && arguments["bundleId"] == nil {
            return try Self.json(
                NSWorkspace.shared.runningApplications.filter {
                    !$0.isTerminated && Self.isForPeople($0) && $0.processIdentifier != getpid()
                }.map(AppSummary.init))
        }
        let app = try resolveRunning(arguments)
        let pid = app.processIdentifier
        let name = app.localizedName ?? Self.names(of: app).first ?? ""
        let axWindows = Self.elements(AXUIElementCreateApplication(pid), kAXWindowsAttribute)
        return try Self.json(
            OhmMacComputerWindow.usable(OhmMacComputerWindow.all(of: pid)).map { w in
                let ax = axWindows.first { OhmMacComputerSPI.windowID(of: $0) == w.id }
                return WindowSummary(
                    windowId: w.id, app: name, bundleId: app.bundleIdentifier, pid: pid,
                    title: ax.flatMap { Self.string($0, kAXTitleAttribute) } ?? w.title,
                    bounds: ComputerBounds(w.boundsNow), onScreen: w.isOnScreen,
                    minimized: ax.flatMap { (Self.attribute($0, kAXMinimizedAttribute) as? NSNumber)?.boolValue }
                        ?? false,
                    hidden: app.isHidden, hasSheet: ax.map { Self.sheet(in: $0) != nil } ?? false)
            })
    }

    private func resolveOrOpen(_ arguments: Arguments, allowOpen: Bool) async throws -> (NSRunningApplication, Bool) {
        func hasWindow(_ app: NSRunningApplication) -> Bool {
            OhmMacComputerWindow.all(of: app.processIdentifier).contains { !$0.isUtility }
        }
        let live = try? resolveRunning(arguments)
        // Opening an app that runs without a window has it open one.
        if let live, !allowOpen || hasWindow(live) { return (live, false) }
        let (url, name) =
            try live.flatMap { app in app.bundleURL.map { ($0, app.localizedName ?? "") } }
            ?? { ($0.0, $0.1.app.name) }(resolveInstalled(arguments))
        guard allowOpen else {
            throw BrowserBridgeError.scriptError(
                "\(name) is not running. Pass `open: true` on `state` to launch it in the background.")
        }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = false
        let opened: NSRunningApplication
        do { opened = try await NSWorkspace.shared.openApplication(at: url, configuration: config) } catch {
            throw BrowserBridgeError.scriptError(
                "\(name) (\(url.path)) did not open: \(error.localizedDescription)")
        }
        for _ in 0..<(live == nil ? 40 : 15) where !hasWindow(opened) {
            try await Task.sleep(for: .milliseconds(100))
        }
        return (opened, true)
    }

    private static func isForPeople(_ app: NSRunningApplication) -> Bool {
        app.activationPolicy == .regular
            || (app.activationPolicy == .accessory
                && (app.bundleIdentifier == "com.apple.controlcenter"
                    || (app.bundleURL?.path.hasPrefix("/System/") == false
                        && app.bundleURL?.pathExtension == "app"
                        && app.bundleURL?.path.contains(".app/") == false)))
    }

    private func resolveRunning(_ arguments: Arguments) throws -> NSRunningApplication {
        let (bundleID, name) = (arguments["bundleId"]?.stringValue, arguments["app"]?.stringValue)
        let all = NSWorkspace.shared.runningApplications.filter { !$0.isTerminated && Self.isForPeople($0) }
        var hits = bundleID.map { b in all.filter { $0.bundleIdentifier?.lowercased() == b.lowercased() } } ?? []
        var isSubstring = false
        if hits.isEmpty, let name {
            let t = Self.stripApp(name).lowercased()
            hits = all.filter {
                $0.bundleIdentifier?.lowercased() == t || Self.names(of: $0).contains { $0.lowercased() == t }
            }
            if hits.isEmpty {
                isSubstring = true
                hits = all.filter {
                    $0.bundleIdentifier?.lowercased().contains(t) == true
                        || Self.names(of: $0).contains { $0.lowercased().contains(t) }
                }
            }
        }
        if isSubstring, hits.count > 1 {
            let choices = hits.map { "\($0.localizedName ?? "?") (\($0.bundleIdentifier ?? "no bundleId"))" }
                .joined(separator: ", ")
            throw BrowserBridgeError.scriptError(
                "Multiple running apps match `\(name ?? "")`: \(choices). Name it by bundleId.")
        }
        guard let app = hits.first(where: { $0.activationPolicy == .regular }) ?? hits.first else {
            throw BrowserBridgeError.scriptError("No running app matched \(name ?? bundleID ?? "").")
        }
        let prot = Self.protection(bundleID: app.bundleIdentifier, names: Self.names(of: app))
        guard prot != .refused, app.processIdentifier != getpid(), app.bundleIdentifier != Self.panelService else {
            throw BrowserBridgeError.unsupportedAction(
                "Computer use never reaches Ohm itself, password managers or system security prompts.")
        }
        return app
    }

    private func resolveInstalled(_ arguments: Arguments) throws -> (URL, ComputerTarget) {
        let (bundleID, name, ws) = (
            arguments["bundleId"]?.stringValue, arguments["app"]?.stringValue, NSWorkspace.shared
        )
        let url =
            bundleID.flatMap(ws.urlForApplication(withBundleIdentifier:))
            ?? name.flatMap { n in
                ws.urlForApplication(withBundleIdentifier: n)
                    ?? [
                        "/Applications", "/Applications/Utilities", "/System/Applications",
                        "/System/Applications/Utilities", NSHomeDirectory() + "/Applications",
                    ]
                    .map { URL(filePath: $0).appending(path: Self.stripApp(n) + ".app") }
                    .first { FileManager.default.fileExists(atPath: $0.path) }
            }
        guard let url else {
            throw BrowserBridgeError.scriptError("No app named \(name ?? bundleID ?? "") is running or installed.")
        }
        let bundle = Bundle(url: url)
        let names =
            [url.deletingPathExtension().lastPathComponent]
            + ["CFBundleDisplayName", "CFBundleName"].compactMap { bundle?.object(forInfoDictionaryKey: $0) as? String }
        let prot = Self.protection(bundleID: bundle?.bundleIdentifier, names: names)
        guard prot != .refused, bundle?.bundleIdentifier != Self.panelService else {
            throw BrowserBridgeError.unsupportedAction(
                "Computer use never reaches Ohm itself, password managers or system security prompts.")
        }
        return (
            url,
            ComputerTarget(
                app: ComputerApp(name: names.first ?? "", bundleID: bundle?.bundleIdentifier ?? ""), protection: prot)
        )
    }

    /// The window an action is meant for: the one it names, or the one its state or ref is of, whichever the app would
    /// answer with now.
    private func windowID(of arguments: Arguments, pid: pid_t, chatID: UUID) -> CGWindowID? {
        if let id = arguments["windowId"]?.intValue { return CGWindowID(id) }
        let (stateID, ref) = (arguments["state"]?.stringValue, arguments["ref"]?.stringValue)
        return state.withLock { s in
            stateID.flatMap { s.store.snapshot(id: $0)?.windowID }
                ?? ref.flatMap { ref in
                    s.elements.first { $0.key.agentID == chatID && $0.key.pid == pid && $0.value[ref] != nil }?
                        .key.windowID
                }
        }
    }

    private func resolveWindow(of app: NSRunningApplication, requestedID: CGWindowID?) -> (
        window: OhmMacComputerWindow?, axElement: AXUIElement?
    ) {
        let cgWindows = OhmMacComputerWindow.all(of: app.processIdentifier)
        let appEl = AXUIElementCreateApplication(app.processIdentifier)
        var candidates: [AXUIElement] = []
        for attr in [kAXFocusedWindowAttribute, kAXMainWindowAttribute] {
            if let w = Self.element(appEl, attr) {
                if let s = Self.sheet(in: w) { candidates.append(s) }
                candidates.append(w)
            }
        }
        for w in Self.elements(appEl, kAXWindowsAttribute) {
            if let s = Self.sheet(in: w) { candidates.append(s) }
            candidates.append(w)
        }
        if candidates.isEmpty {
            candidates = Self.elements(appEl, kAXChildrenAttribute).filter {
                [kAXWindowRole, kAXSheetRole, "AXDialog"].contains(Self.string($0, kAXRoleAttribute))
            }
        }
        func near(_ a: CGRect, _ b: CGRect, tol: CGFloat = 4) -> Bool {
            abs(a.minX - b.minX) < tol && abs(a.minY - b.minY) < tol && abs(a.width - b.width) < tol
                && abs(a.height - b.height) < tol
        }
        if let requestedID {
            let cg = cgWindows.first { $0.id == requestedID }
            let ax =
                candidates.first { OhmMacComputerSPI.windowID(of: $0) == requestedID }
                ?? candidates.first { el in cg.flatMap { c in Self.frame(of: el).map { near($0, c.bounds) } } ?? false }
            return (cg, ax)
        }
        let found = candidates.compactMap { ax -> (window: OhmMacComputerWindow, ax: AXUIElement, distance: Int)? in
            let id = OhmMacComputerSPI.windowID(of: ax)
            guard
                let window = cgWindows.first(where: { $0.id == id })
                    ?? Self.frame(of: ax).flatMap({ f in cgWindows.first { near($0.bounds, f) } })
            else { return nil }
            let isSheet = Self.string(ax, kAXRoleAttribute) == kAXSheetRole
            return (window, ax, window.distance(title: Self.string(ax, kAXTitleAttribute), isSheet: isSheet))
        }
        let listed = OhmMacComputerWindow.usable(cgWindows).first
        guard let best = found.min(by: { $0.distance < $1.distance }) else { return (listed, candidates.first) }
        // Accessibility can leave out the window a person sees while it lists the app's own small ones.
        if best.window.isUtility, best.distance > 0, let listed, !listed.isUtility { return (listed, nil) }
        return (best.window, best.ax)
    }

    func axWindowElement(for windowID: CGWindowID, pid: pid_t) -> AXUIElement? {
        NSRunningApplication(processIdentifier: pid).flatMap { resolveWindow(of: $0, requestedID: windowID).axElement }
    }

    private func walkTree(
        of root: AXUIElement, focused: AXUIElement? = nil, limits: ComputerOutlineLimits = .look
    ) -> ComputerOutlineWalk<AXUIElement> {
        ComputerOutlineWalk(
            of: root, limits: limits, read: { Self.reading(of: $0, childLimit: limits.children) },
            isFocused: { el in focused.map { CFEqual($0, el) } ?? false }, isEditable: Self.isEditable)
    }

    private static func reading(of el: AXUIElement, childLimit: Int) -> ComputerElementReading<AXUIElement>? {
        var raw: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(el, readAttributes as CFArray, [], &raw) == .success,
            let v = raw as? [AnyObject], v.count == readAttributes.count, let role = v[0] as? String, !role.isEmpty
        else { return nil }
        let secure = role == "AXSecureTextField" || (v[1] as? String) == "AXSecureTextField"
        // AppKit's search fields don't say what they are for.
        let fallback = (v[1] as? String) == kAXSearchFieldSubrole ? "Search" : nil
        let name = [v[2] as? String, v[3] as? String, v[4] as? String, fallback].compactMap {
            $0?.trimmingCharacters(in: .whitespacesAndNewlines)
        }.first { !$0.isEmpty }
        let value =
            (secure || valuelessRoles.contains(role))
            ? nil : string(el, kAXValueAttribute).flatMap { $0.isEmpty ? nil : $0 }
        var (children, hidden) = ((v[8] as? [AXUIElement]) ?? [], 0)
        if role == kAXTableRole || role == kAXOutlineRole {
            let vis = elements(el, kAXVisibleRowsAttribute)
            children = vis.isEmpty ? elements(el, kAXVisibleChildrenAttribute) : vis
            hidden = max(0, attributeCount(el, kAXRowsAttribute) - children.count)
        }
        hidden += max(0, children.count - childLimit)
        return ComputerElementReading(
            role: role, name: name, value: value, enabled: (v[5] as? NSNumber)?.boolValue, isSecure: secure,
            frame: frame(position: v[6], size: v[7]), children: children, hiddenRows: hidden)
    }

    /// Asks an app that builds its accessibility only when wanted to do so, once.
    private func wakeLazyTreeIfNeeded(app: NSRunningApplication) -> Bool {
        let pid = app.processIdentifier
        guard !state.withLock({ $0.wokePIDs.contains(pid) }), let url = app.bundleURL else { return false }
        let isChromium =
            (Bundle(url: url)?.object(forInfoDictionaryKey: "NSPrincipalClass") as? String) == "BrowserCrApplication"
            || (try? FileManager.default.contentsOfDirectory(atPath: url.appending(path: "Contents/Frameworks").path))?
                .contains { $0.contains("Chromium") || $0.contains("Electron") || $0.hasSuffix("CEF.framework") }
                == true
        state.withLock { _ = $0.wokePIDs.insert(pid) }
        let appEl = AXUIElementCreateApplication(pid)
        // `AXEnhancedUserInterface` changes how AppKit apps move their windows. A WebKit page wakes by being read.
        for attr in ["AXManualAccessibility"] + (isChromium ? ["AXEnhancedUserInterface"] : []) {
            AXUIElementSetAttributeValue(appEl, attr as CFString, kCFBooleanTrue)
        }
        return true
    }

    private func resolveElement(
        ref: String, stateID: String?, chatID: UUID, app: NSRunningApplication, window: OhmMacComputerWindow,
        axWindow: AXUIElement?
    ) -> AXUIElement? {
        let key = WindowKey(agentID: chatID, pid: app.processIdentifier, windowID: window.id)
        let (kept, shown, lone) = state.withLock { s in
            (
                s.elements[key]?[ref],
                stateID.flatMap { s.store.snapshot(id: $0) }?.nodes.first { $0.ref == ref },
                s.store.refs(chatID: chatID, pid: key.pid, windowID: key.windowID)
            )
        }
        guard let old = shown ?? kept?.node else { return nil }
        // Apps use a row or button again for something else, so it has to be what the agent was shown.
        if let kept, Self.string(kept.element, kAXRoleAttribute) == old.role,
            Self.name(of: kept.element).map({ ComputerSecrets.redactText($0) }) == old.name
        {
            return kept.element
        }
        // One that had a double when it was shown could be taken for that one, now that it is gone.
        guard let axWindow, lone[old.identity] == ref else { return nil }
        let fresh = walkTree(of: axWindow, limits: .search)
        return ComputerSnapshot.refind(old, in: fresh.nodes, truncated: fresh.isTruncated).map { fresh.elements[$0] }
    }

    // MARK: - Actions - Safety & Helpers

    /// Whether a click at `point` could close, minimize or zoom the window. The rest of its toolbar is fair game.
    private func isTrafficLight(at point: CGPoint, in window: OhmMacComputerWindow, axWindow: AXUIElement?) -> Bool {
        guard let axWindow else { return window.isTrafficLight(at: point, .unknown) }
        if Self.string(axWindow, kAXRoleAttribute) == kAXSheetRole { return false }
        let answers = [kAXCloseButtonAttribute, kAXMinimizeButtonAttribute, kAXZoomButtonAttribute].map {
            name in
            var value: CFTypeRef?
            let error = AXUIElementCopyAttributeValue(axWindow, name as CFString, &value)
            let button = value.flatMap { CFGetTypeID($0) == AXUIElementGetTypeID() ? ($0 as! AXUIElement) : nil }
            return OhmMacComputerWindow.TrafficLights.answer(error, frame: button.flatMap(Self.frame(of:)))
        }
        return window.isTrafficLight(at: point, .init(answers))
    }

    private func weighAct(_ arguments: Arguments, app: NSRunningApplication, chatID: UUID) -> ([String], Bool) {
        guard let kindRaw = arguments["do"]?.stringValue?.lowercased(),
            let kind = BrowserComputerActKind(rawValue: kindRaw)
        else { return ([], false) }
        let picked = resolveWindow(
            of: app, requestedID: windowID(of: arguments, pid: app.processIdentifier, chatID: chatID))
        guard let window = picked.window else { return ([], false) }
        let axWindow = picked.axElement
        let defaultBtn = axWindow.flatMap { Self.element($0, kAXDefaultButtonAttribute) }
        let title = axWindow.flatMap { Self.string($0, kAXTitleAttribute) } ?? window.title ?? ""
        let liveWalk = axWindow.map { walkTree(of: $0) }
        let shownText = (liveWalk?.nodes ?? []).compactMap { n in
            n.secure == true ? nil : [n.name, n.value].compactMap { $0 }.joined(separator: " ")
        }.joined(separator: " ")
        let hasCardFields = (liveWalk?.nodes ?? []).contains {
            Self.textRoles.contains($0.role) && ComputerSecrets.isSecretField(name: $0.name ?? "")
        }

        func control(of el: AXUIElement) -> AgentPaymentCheck.Control {
            let role = Self.string(el, kAXRoleAttribute) ?? ""
            let isField = Self.textRoles.contains(role)
            let isSec = Self.isSecure(el)
            let name =
                Self.string(el, kAXTitleAttribute) ?? Self.string(el, kAXDescriptionAttribute)
                ?? ((isSec || isField) ? nil : Self.string(el, kAXValueAttribute)) ?? ""
            let paymentRole =
                switch role {
                case _ where isField: "textbox"
                case kAXPopUpButtonRole: "button"
                case kAXRadioButtonRole: "radio"
                case kAXImageRole: "img"
                default: role.hasPrefix("AX") ? String(role.dropFirst(2)).lowercased() : role.lowercased()
                }
            return AgentPaymentCheck.Control(
                name: name, role: paymentRole,
                isSubmit: defaultBtn.map { CFEqual(el, $0) } ?? false)
        }

        func weighClick(on el: AXUIElement?) -> ([String], Bool) {
            var controls: [AgentPaymentCheck.Control] = []
            var cursor = el
            // A button label can be several groups deep. Bound the walk for malformed AX trees.
            for _ in 0..<12 {
                guard let current = cursor, let role = Self.string(current, kAXRoleAttribute),
                    role != kAXWindowRole, role != "AXWebArea"
                else { break }
                controls.append(control(of: current))
                cursor = Self.element(current, kAXParentAttribute)
            }
            let pays = ComputerPaymentWeigher.pays(
                clicking: controls, windowTitle: title, shownText: shownText, hasCardFields: hasCardFields)
            return (controls.map(\.name).filter { !$0.isEmpty }, pays)
        }

        func weighKey() -> ([String], Bool) {
            let focused = Self.focusedElement(of: app).map(control(of:))
            let standing = defaultBtn.map(control(of:))
            let pays = ComputerPaymentWeigher.paysKey(
                focused: focused, defaultButton: standing, windowTitle: title, shownText: shownText,
                hasCardFields: hasCardFields)
            return ([standing, focused].compactMap { $0?.name }.filter { !$0.isEmpty }, pays)
        }

        func elementAtPicturePoint() -> AXUIElement? {
            guard let stateID = arguments["state"]?.stringValue,
                let x = arguments["x"]?.doubleValue, let y = arguments["y"]?.doubleValue,
                let snap = state.withLock({ $0.store.snapshot(id: stateID) }),
                case .success(let pt) = snap.screenPoint(forPictureX: x, y: y)
            else { return nil }
            // Check live walk bounds first (works on covered/background windows where system hit-test returns covering app).
            if let liveWalk,
                let hit = liveWalk.nodes.enumerated()
                    .filter({ $0.element.role != kAXWindowRole && $0.element.bounds?.rect.contains(pt) == true })
                    .min(by: {
                        let (a, b) = ($0.element.bounds?.rect ?? .zero, $1.element.bounds?.rect ?? .zero)
                        return a.width * a.height < b.width * b.height
                    })
            {
                return liveWalk.elements[hit.offset]
            }
            var sysHit: AXUIElement?
            return AXUIElementCopyElementAtPosition(
                AXUIElementCreateSystemWide(), Float(pt.x), Float(pt.y), &sysHit) == .success ? sysHit : nil
        }

        switch kind {
        case .click, .set, .drag:
            if let ref = arguments["ref"]?.stringValue {
                return weighClick(
                    on: resolveElement(
                        ref: ref, stateID: arguments["state"]?.stringValue, chatID: chatID, app: app, window: window,
                        axWindow: axWindow))
            }
            if arguments["x"] != nil && arguments["y"] != nil { return weighClick(on: elementAtPicturePoint()) }
            return kind == .click ? ([], false) : weighClick(on: nil)
        case .key:
            return ["return", "enter", "space", " "].contains(arguments["key"]?.stringValue?.lowercased() ?? "")
                ? weighKey() : ([], false)
        case .type:
            // Typing in a field can take a click on it first.
            if let ref = arguments["ref"]?.stringValue,
                let field = resolveElement(
                    ref: ref, stateID: arguments["state"]?.stringValue, chatID: chatID, app: app, window: window,
                    axWindow: axWindow
                ).flatMap(Self.field(for:))
            {
                let click = weighClick(on: field)
                if click.1 { return click }
            }
            return arguments["text"]?.stringValue?.contains(where: \.isNewline) == true ? weighKey() : ([], false)
        case .menu:
            let path = arguments["path"]?.arrayValue?.compactMap(\.stringValue) ?? []
            guard !path.isEmpty,
                let bar = Self.element(AXUIElementCreateApplication(app.processIdentifier), kAXMenuBarAttribute)
            else { return ([], false) }
            var current = bar
            for (i, seg) in path.enumerated() {
                guard
                    let match = Self.elements(current, kAXChildrenAttribute).first(where: {
                        Self.titleMatches(Self.string($0, kAXTitleAttribute), seg)
                    })
                else { return ([], false) }
                if i == path.count - 1 { return weighClick(on: match) }
                current =
                    Self.elements(match, kAXChildrenAttribute).first {
                        Self.string($0, kAXRoleAttribute) == kAXMenuRole
                    } ?? match
            }
            return ([], false)
        case .scroll, .select, .show: return ([], false)
        }
    }

    private func postMouse(
        _ type: NSEvent.EventType, at point: CGPoint, in window: OhmMacComputerWindow, flags: CGEventFlags, count: Int,
        pressure: Float, front: Bool
    ) -> Bool {
        if front {
            // One made for a window reaches it only while the pointer is already there.
            guard let kind = CGEventType(rawValue: UInt32(type.rawValue)),
                let ev = CGEvent(
                    mouseEventSource: CGEventSource(stateID: .hidSystemState), mouseType: kind,
                    mouseCursorPosition: point,
                    mouseButton: [.rightMouseDown, .rightMouseUp].contains(kind) ? .right : .left)
            else { return false }
            ev.flags = flags
            ev.setIntegerValueField(.mouseEventClickState, value: Int64(count))
            state.withLock { s in
                for chat in s.fronts.keys where s.fronts[chat]?.pid == window.pid { s.fronts[chat]?.clicked = point }
            }
            return post(ev, to: window.pid, front: true)
        }
        let num = state.withLock { s -> Int in
            defer { s.eventNumber += 1 }
            return s.eventNumber
        }
        let bounds = window.boundsNow
        let local = CGPoint(x: point.x - bounds.minX, y: point.y - bounds.minY)
        guard
            let ev = NSEvent.mouseEvent(
                with: type, location: OhmMacComputerWindow.eventLocation(for: local),
                modifierFlags: NSEvent.ModifierFlags(rawValue: UInt(flags.rawValue)),
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: Int(window.id), context: nil, eventNumber: num, clickCount: count, pressure: pressure)?
                .cgEvent
        else { return false }
        window.aim(ev, at: local, bounds: bounds)
        return post(ev, to: window.pid, front: false)
    }

    /// Sends `ev` as the person's hardware would while the app is still in front, or straight to the app. In front it
    /// answers false rather than reach another app, but for a release, which always follows its press.
    private func post(_ ev: CGEvent, to pid: pid_t, front: Bool) -> Bool {
        guard front else {
            ev.postToPid(pid)
            return true
        }
        let isRelease = [.keyUp, .leftMouseUp, .rightMouseUp].contains(ev.type)
        guard isRelease || OhmMacComputerSPI.frontApp?.processIdentifier == pid else { return false }
        ev.post(tap: .cghidEventTap)
        state.withLock { $0.postedInFront = .now }
        return true
    }

    private func runOnQueue<T: Sendable>(pid: pid_t, _ work: @escaping @Sendable () -> T) async -> T {
        let q = state.withLock { s -> DispatchQueue in
            if let q = s.queues[pid] { return q }
            let q = DispatchQueue(label: "app.ohm.computer.\(pid)", qos: .userInitiated)
            s.queues[pid] = q
            return q
        }
        return await withCheckedContinuation { cont in q.async { cont.resume(returning: work()) } }
    }

    private static func normalizedSecrets(from nodes: [ComputerNode], windowBounds: CGRect) -> [CGRect]? {
        guard windowBounds.width > 0, windowBounds.height > 0 else { return [] }
        var rects: [CGRect] = []
        for n in nodes {
            let isField = textRoles.contains(n.role)
            let isSec =
                n.secure == true
                || (isField && ComputerSecrets.isSecretField(name: n.name ?? "") && !(n.value ?? "").isEmpty)
                || ((isField || n.role == "AXStaticText") && (n.value?.contains("[redacted]") == true))
            guard isSec else { continue }
            guard let b = n.bounds?.rect, !b.isEmpty else { return nil }
            guard b.intersects(windowBounds) else { continue }
            rects.append(
                CGRect(
                    x: (b.minX - windowBounds.minX) / windowBounds.width,
                    y: (b.minY - windowBounds.minY) / windowBounds.height,
                    width: b.width / windowBounds.width, height: b.height / windowBounds.height))
        }
        return rects
    }

    private static func fastJPEG(_ image: CGImage) -> Data? {
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: 0.72] as CFDictionary)
        return CGImageDestinationFinalize(dest) ? (out as Data) : nil
    }

    private static func protection(bundleID: String?, names: [String]) -> BrowserComputerAppProtection {
        var result: BrowserComputerAppProtection = .standard
        for n in names + [""] {
            let p = BrowserComputerAppProtection(bundleID: bundleID, appName: n)
            if p == .refused { return .refused }
            if p == .alwaysAsk { result = .alwaysAsk }
        }
        return result
    }

    /// Whether the person typed or clicked in the app just now. What Ohm posted there itself doesn't count.
    private func isPersonActive(in app: NSRunningApplication) -> Bool {
        guard OhmMacComputerSPI.frontApp?.processIdentifier == app.processIdentifier else { return false }
        let idle = min(
            CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .keyDown),
            CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .leftMouseDown))
        let own = state.withLock { $0.postedInFront }.map { (ContinuousClock.now - $0) / .seconds(1) } ?? .infinity
        return idle < 0.7 && idle < own - 0.05
    }

    /// Tells the app it is active, which it has to think to take keys.
    private static func primeBackgroundFocus(window: OhmMacComputerWindow) {
        NSEvent.otherEvent(
            with: .appKitDefined, location: .zero, modifierFlags: NSEvent.ModifierFlags(rawValue: 0xc0000),
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: Int(window.id), context: nil, subtype: 1,
            data1: 0, data2: 0)?
            .cgEvent?.postToPid(window.pid)
    }

    /// Makes `window` the one its app's keys and clicks go to, without raising it. A click in a window that isn't only
    /// makes it so in web pages and lists, so one far outside it, with ⌘ held to leave it where it is, comes first.
    private func makeKey(_ window: OhmMacComputerWindow) {
        Self.primeBackgroundFocus(window: window)
        let away = CGPoint(x: window.boundsNow.minX - 4_000, y: window.boundsNow.minY - 4_000)
        for (type, pressure) in [(NSEvent.EventType.leftMouseDown, Float(1)), (.leftMouseUp, 0)] {
            _ = postMouse(type, at: away, in: window, flags: .maskCommand, count: 1, pressure: pressure, front: false)
        }
        Thread.sleep(forTimeInterval: 0.03)
    }

    /// Readies the app to take keys in `window`. One that already has the keyboard keeps its popovers open.
    private func primeKeyboard(
        for focused: AXUIElement?, in window: OhmMacComputerWindow, axWindow: AXUIElement?
    ) {
        let app = NSRunningApplication(processIdentifier: window.pid)
        if let app, hasKeyboard(window, axWindow: axWindow, focused: focused, app: app) != true {
            makeKey(window)
        } else {
            Self.primeBackgroundFocus(window: window)
        }
    }

    private func postUnicode(_ text: String, to pid: pid_t, front: Bool) -> Bool {
        let src = CGEventSource(stateID: .privateState)
        var chunk: [UniChar] = []
        func flush() -> Bool {
            guard !chunk.isEmpty else { return true }
            defer { chunk.removeAll(keepingCapacity: true) }
            for isDown in [true, false] {
                guard let ev = CGEvent(keyboardEventSource: src, virtualKey: 0, keyDown: isDown) else { return true }
                ev.keyboardSetUnicodeString(stringLength: chunk.count, unicodeString: chunk)
                guard post(ev, to: pid, front: front) else { return false }
            }
            return true
        }
        for ch in text {
            let units = Array(ch.utf16)
            if chunk.count + units.count > 20, !flush() { return false }
            chunk.append(contentsOf: units)
        }
        return flush()
    }

    private func postKeyCode(_ code: UInt16, flags: CGEventFlags, to pid: pid_t, front: Bool) -> Bool {
        let src = CGEventSource(stateID: .privateState)
        for isDown in [true, false] {
            guard let ev = CGEvent(keyboardEventSource: src, virtualKey: code, keyDown: isDown) else { return true }
            ev.flags = flags
            guard post(ev, to: pid, front: front) else { return false }
        }
        return true
    }

    private static func titleMatches(_ title: String?, _ want: String) -> Bool {
        guard let title else { return false }
        let norm = { (s: String) in
            s.replacingOccurrences(of: "…", with: "...").trimmingCharacters(in: .whitespaces).lowercased()
        }
        return norm(title) == norm(want)
    }

    /// The scroll area `el` is in, or the first one in it.
    private static func scrollArea(around el: AXUIElement) -> AXUIElement? {
        var above: AXUIElement? = el
        for _ in 0..<12 {
            guard let current = above, let role = string(current, kAXRoleAttribute), role != kAXWindowRole else {
                break
            }
            if role == kAXScrollAreaRole { return current }
            above = element(current, kAXParentAttribute)
        }
        var level = [el]
        for _ in 0..<6 {
            level = level.flatMap { elements($0, kAXChildrenAttribute).prefix(40) }
            if let area = level.first(where: { string($0, kAXRoleAttribute) == kAXScrollAreaRole }) { return area }
        }
        return nil
    }

    private static func sheet(in w: AXUIElement) -> AXUIElement? {
        elements(w, kAXChildrenAttribute).first { string($0, kAXRoleAttribute) == kAXSheetRole }
    }

    private static func eventFlags(from value: JSONValue?) -> CGEventFlags {
        (value?.arrayValue?.compactMap(\.stringValue) ?? []).reduce(into: CGEventFlags()) {
            if let f = modifierFlags[$1.lowercased()] { $0.insert(f) }
        }
    }

    private static func region(from value: JSONValue?) -> CGRect? {
        let n = value?.arrayValue?.compactMap(\.doubleValue) ?? []
        return (n.count == 4 && n[2] > 0 && n[3] > 0) ? CGRect(x: n[0], y: n[1], width: n[2], height: n[3]) : nil
    }

    private static func names(of app: NSRunningApplication) -> [String] {
        [app.localizedName, app.bundleURL?.deletingPathExtension().lastPathComponent].compactMap { $0 }
    }

    private static func stripApp(_ name: String) -> String {
        let last = name.split(separator: "/").last.map(String.init) ?? name
        return last.lowercased().hasSuffix(".app") ? String(last.dropLast(4)) : last
    }

    private static func json<T: Encodable>(_ value: T) throws -> String {
        String(decoding: try JSONEncoder().encode(value), as: UTF8.self)
    }
    private static func encode(_ reply: ComputerReply) -> String {
        String(decoding: (try? JSONEncoder().encode(reply)) ?? Data(#"{"ok":false}"#.utf8), as: UTF8.self)
    }

    // MARK: - Actions - AX Helpers

    static func secretElement(for el: AXUIElement) -> ComputerSecretElement<AXUIElement>? {
        var raw: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(el, readAttributes as CFArray, [], &raw) == .success,
            let v = raw as? [AnyObject], v.count == readAttributes.count, let role = v[0] as? String
        else { return nil }
        return ComputerSecretElement(
            role: role, name: (v[2] as? String) ?? (v[3] as? String) ?? (v[4] as? String), value: nil,
            isSecure: role == "AXSecureTextField" || (v[1] as? String) == "AXSecureTextField",
            frame: frame(position: v[6], size: v[7]), children: (v[8] as? [AXUIElement]) ?? [])
    }
    static func attribute(_ el: AXUIElement, _ name: String) -> AnyObject? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(el, name as CFString, &value) == .success ? value : nil
    }
    static func string(_ el: AXUIElement, _ name: String) -> String? { attribute(el, name) as? String }
    static func element(_ el: AXUIElement, _ name: String) -> AXUIElement? {
        guard let raw = attribute(el, name), CFGetTypeID(raw) == AXUIElementGetTypeID() else { return nil }
        return (raw as! AXUIElement)
    }
    static func elements(_ el: AXUIElement, _ name: String) -> [AXUIElement] {
        attribute(el, name) as? [AXUIElement] ?? []
    }
    static func attributeCount(_ el: AXUIElement, _ name: String) -> Int {
        var c: CFIndex = 0
        return AXUIElementGetAttributeValueCount(el, name as CFString, &c) == .success ? max(0, c) : 0
    }
    static func focusedElement(of app: NSRunningApplication) -> AXUIElement? {
        element(AXUIElementCreateApplication(app.processIdentifier), kAXFocusedUIElementAttribute)
    }
    static func name(of el: AXUIElement) -> String? {
        [kAXTitleAttribute, kAXDescriptionAttribute, kAXPlaceholderValueAttribute].lazy
            .compactMap { string(el, $0)?.trimmingCharacters(in: .whitespacesAndNewlines) }.first { !$0.isEmpty }
            ?? (string(el, kAXSubroleAttribute) == kAXSearchFieldSubrole ? "Search" : nil)
    }
    static func isEditable(_ el: AXUIElement) -> Bool {
        let role = string(el, kAXRoleAttribute) ?? ""
        if textRoles.contains(role) {
            return isSettable(el, kAXValueAttribute) || isSettable(el, kAXFocusedAttribute)
        }
        // A label can let its text be selected.
        return role != kAXStaticTextRole && !ComputerPressRole.contains(role)
            && isSettable(el, kAXSelectedTextRangeAttribute)
    }
    static func center(of el: AXUIElement) -> CGPoint? {
        frame(of: el).flatMap { $0.isEmpty ? nil : CGPoint(x: $0.midX, y: $0.midY) }
    }
    static func isSecure(_ el: AXUIElement) -> Bool {
        string(el, kAXRoleAttribute) == "AXSecureTextField" || string(el, kAXSubroleAttribute) == "AXSecureTextField"
    }
    static func set(_ el: AXUIElement, _ name: String, _ value: CFTypeRef) -> Bool {
        AXUIElementSetAttributeValue(el, name as CFString, value) == .success
    }
    static func actions(of el: AXUIElement) -> [String] {
        var raw: CFArray?
        return AXUIElementCopyActionNames(el, &raw) == .success ? (raw as? [String] ?? []) : []
    }
    static func isSettable(_ el: AXUIElement, _ name: String) -> Bool {
        var settable: DarwinBoolean = false
        return AXUIElementIsAttributeSettable(el, name as CFString, &settable) == .success && settable.boolValue
    }
    static func frame(of el: AXUIElement) -> CGRect? {
        frame(position: attribute(el, kAXPositionAttribute), size: attribute(el, kAXSizeAttribute))
    }
    static func frame(position: AnyObject?, size: AnyObject?) -> CGRect? {
        var o = CGPoint.zero
        var s = CGSize.zero
        guard let position, let size, CFGetTypeID(position) == AXValueGetTypeID(),
            CFGetTypeID(size) == AXValueGetTypeID(), AXValueGetValue(position as! AXValue, .cgPoint, &o),
            AXValueGetValue(size as! AXValue, .cgSize, &s)
        else { return nil }
        return CGRect(origin: o, size: s)
    }
}
