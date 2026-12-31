import AppKit
import ApplicationServices
import Carbon.HIToolbox
import ImageIO
import OhmAgentRuntime
import Synchronization
import UniformTypeIdentifiers

/// Uninvasive driver for other Mac apps.
/// Shape: find the target, ask if a safety rule says so, send once, pause ~2 frames, look once, answer.
final class OhmMacComputer: Sendable {
    // MARK: - Types

    typealias Arguments = [String: JSONValue]
    private typealias ActResult = (effect: ComputerEffect, note: String?, windowID: CGWindowID?)
    private struct AXList: @unchecked Sendable { let items: [AXUIElement] }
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

    private struct ElementKey: Hashable, Sendable {
        let agentID: UUID
        let pid: pid_t
        let windowID: CGWindowID
        let ref: String
    }

    private final class KeptElement: @unchecked Sendable {
        let element: AXUIElement
        init(_ element: AXUIElement) { self.element = element }
    }

    private struct State {
        var store = ComputerStateStore()
        var queues: [pid_t: DispatchQueue] = [:]
        var elements: [ElementKey: KeptElement] = [:]
        var wokePIDs: Set<pid_t> = []
        var eventNumber = 1
    }

    // MARK: - Static Variables

    static let shared = OhmMacComputer()
    static let enabledKey = "ohm.ask.computerUseEnabled"
    private static let defaultChatID = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
    private static let panelService = "com.apple.appkit.xpc.openAndSavePanelService"
    private static let imageSide: CGFloat = 1_280
    private static let settlePause: Duration = .milliseconds(32)
    private static let readAttributes = [
        kAXRoleAttribute, kAXSubroleAttribute, kAXTitleAttribute, kAXDescriptionAttribute,
        kAXPlaceholderValueAttribute, kAXEnabledAttribute, kAXFocusedAttribute,
        kAXPositionAttribute, kAXSizeAttribute, kAXChildrenAttribute,
    ]
    private static let valuelessRoles: Set<String> = [
        "AXWindow", "AXSheet", "AXGroup", "AXButton", "AXScrollArea", "AXSplitGroup", "AXToolbar", "AXTable",
        "AXOutline", "AXList", "AXRow", "AXColumn", "AXCell", "AXImage", "AXMenuBar", "AXMenuBarItem", "AXMenu",
        "AXMenuItem", "AXWebArea", "AXUnknown",
    ]
    private static let textRoles: Set<String> = ["AXTextField", "AXTextArea", "AXComboBox"]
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
                capturePicture: wantPic, region: region, forceFull: wantFull, query: query,
                noteOverride: openNote, opened: wasOpened ? true : nil)
            if let waitText, let deadline, ContinuousClock.now < deadline {
                if ComputerStateStore.contains(waitText, in: reply.outline ?? "") == waitGone {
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
        effect: ComputerEffect? = nil, ok: Bool = true, opened: Bool? = nil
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
                let list = OhmMacComputerWindow.all(of: pid)
                return requestedWindowID.flatMap { id in list.first { $0.id == id } } ?? list.first
            }() : nil
        async let speculativeShot: (image: CGImage, bounds: CGRect)? = {
            guard let target = quickWindow else { return nil }
            return try? await OhmWindowPictures.captureRaw(target, side: Self.imageSide)
        }()
        let read = await runOnQueue(pid: pid) { () -> (OhmMacComputerWindow?, String?, [ComputerNode], AXList, Bool) in
            let picked = self.resolveWindow(of: app, requestedID: requestedWindowID)
            guard let w = picked.window else { return (nil, nil, [], AXList(items: []), false) }
            guard let ax = picked.axElement else { return (w, w.title, [], AXList(items: []), false) }
            var walk = self.walkTree(of: ax)
            if walk.nodes.count <= 4, self.wakeLazyTreeIfNeeded(app: app) {
                Thread.sleep(forTimeInterval: 0.12)
                walk = self.walkTree(of: ax)
            }
            return (
                w, Self.string(ax, kAXTitleAttribute) ?? w.title, walk.nodes, AXList(items: walk.elements),
                walk.truncated
            )
        }
        let prefetched = await speculativeShot
        guard let window = read.0 else {
            return ComputerReply(
                ok: false, effect: .refused, app: appName, bundleId: bundleID, note: "\(appName) has no open window.")
        }
        let title = read.1
        let hasOutline = read.2.contains { node in
            if ["AXWindow", "AXGroup", "AXScrollArea", "AXSplitGroup"].contains(node.role) { return false }
            if node.role == "AXButton", (node.name ?? "").isEmpty, node.depth <= 1 { return false }
            if node.role == "AXStaticText", node.depth <= 1, let title, !title.isEmpty,
                node.value == title || node.name == title
            {
                return false
            }
            return true
        }
        var pic: (w: Int?, h: Int?, b64: String?, mime: String?, note: String?) = (nil, nil, nil, nil, nil)
        if capturePicture || !hasOutline {
            if !CGPreflightScreenCaptureAccess() {
                pic.note = "Screen Recording permission is required for a picture of \(appName)."
            } else if !AXIsProcessTrusted() {
                pic.note = "Accessibility permission is required to redact secrets in a picture of \(appName)."
            } else {
                do {
                    let preSecrets = Self.normalizedSecrets(from: read.2, windowBounds: window.boundsNow)
                    let captured: (image: CGImage, scale: CGFloat)
                    if let prefetched,
                        let quickWindow,
                        quickWindow.id == window.id,
                        prefetched.bounds == window.boundsNow
                    {
                        let before =
                            (!read.4 && !read.2.isEmpty)
                            ? preSecrets : await OhmWindowPictures.scanSecrets(in: window, bounds: prefetched.bounds)
                        // Fields may have moved while the picture was taken, so they are covered where they are now too.
                        let after = await OhmWindowPictures.scanSecrets(in: window, bounds: prefetched.bounds)
                        guard let before, let after else { throw OhmWindowPictures.Failure.secretFrameUnknown }
                        guard prefetched.bounds == window.boundsNow else {
                            throw OhmWindowPictures.Failure.boundsChanged
                        }
                        captured = try OhmWindowPictures.redactAndCrop(
                            prefetched.image, bounds: prefetched.bounds, secrets: before + after, region: region)
                    } else {
                        let pictures = try await OhmWindowPictures(window, side: Self.imageSide)
                        captured = try await pictures.captureWithReason(
                            of: region, preScannedSecrets: preSecrets, hasPreScan: !read.4 && !read.2.isEmpty)
                    }
                    if let jpeg = Self.fastJPEG(captured.image) {
                        pic = (
                            captured.image.width, captured.image.height, jpeg.base64EncodedString(), "image/jpeg", nil
                        )
                    } else {
                        pic.note = "Could not encode the picture of \(appName)."
                    }
                } catch { pic.note = error.localizedDescription }
            }
        }
        let (snap, diff) = state.withLock { s -> (ComputerSnapshot, String?) in
            let prev = s.store.previous(chatID: chatID, pid: pid, windowID: window.id)
            let snap = s.store.record(
                chatID: chatID, app: appName, bundleID: bundleID, pid: pid, windowID: window.id,
                title: title, bounds: ComputerBounds(window.boundsNow), rawNodes: read.2, truncated: read.4,
                imageWidth: pic.w, imageHeight: pic.h, markShown: markShown)
            for (i, node) in snap.nodes.enumerated() where i < read.3.items.count {
                s.elements[ElementKey(agentID: chatID, pid: pid, windowID: window.id, ref: node.ref)] = KeptElement(
                    read.3.items[i])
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
            otherChatInUse ? "Another chat is also using windowId \(window.id)." : nil,
        ].compactMap { $0 }
        return ComputerReply(
            ok: ok, effect: effect, state: snap.stateID, app: appName, bundleId: bundleID, windowId: window.id,
            title: snap.title, bounds: snap.bounds, outline: diff ?? snap.formatOutline(query: query),
            changesOnly: diff != nil, note: notes.isEmpty ? nil : notes.joined(separator: " "),
            imageWidth: pic.w, imageHeight: pic.h, mimeType: pic.mime, base64JPEG: pic.b64, opened: opened)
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
        func refuse(_ msg: String, windowID: CGWindowID? = wid, picture: Bool = false) async throws -> String {
            Self.encode(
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
        if !allowFront, Self.isPersonActive(in: app) {
            return try await refuse("The person is interacting with \(appName). Wait a moment or look again.")
        }

        let (stateID, ref) = (arguments["state"]?.stringValue, arguments["ref"]?.stringValue)
        let (x, y) = (arguments["x"]?.doubleValue, arguments["y"]?.doubleValue)
        var targetWID = wid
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
            case .failure(let err): return try await refuse(err.message, picture: true)
            }
        }
        if kind == .drag, let tx = arguments["toX"]?.doubleValue, let ty = arguments["toY"]?.doubleValue,
            arguments["toRef"] == nil
        {
            switch await validateCoord(tx, ty, wid: targetWID) {
            case .success(let (_, pt)): toPt = pt
            case .failure(let err): return try await refuse(err.message, windowID: targetWID, picture: true)
            }
        }

        let (execWID, execPt, execToPt) = (targetWID, screenPt, toPt)
        let outcome = await runOnQueue(pid: pid) { () -> ActResult in
            guard !app.isTerminated else { return (.refused, "\(appName) quit.", nil) }
            let picked = self.resolveWindow(of: app, requestedID: execWID)
            guard let window = picked.window else { return (.refused, "\(appName) has no open window.", nil) }
            let el = ref.flatMap {
                self.resolveElement(
                    ref: $0, stateID: stateID, chatID: chatID, app: app, window: window, axWindow: picked.axElement)
            }
            if let ref, el == nil {
                return (.refused, "Ref \(ref) is gone or ambiguous after the window changed.", window.id)
            }
            if let el, Self.isSecure(el) {
                return (.refused, "Password fields cannot be read or modified by computer use.", window.id)
            }
            let (savedFront, savedPtr) =
                allowFront ? (OhmMacComputerSPI.frontApp, CGEvent(source: nil)?.location) : (nil, nil)
            if allowFront { app.activate() }
            defer {
                if allowFront {
                    if let savedPtr, let current = CGEvent(source: nil)?.location,
                        hypot(current.x - savedPtr.x, current.y - savedPtr.y) <= 8
                    {
                        CGWarpMouseCursorPosition(savedPtr)
                    }
                    savedFront?.activate()
                }
            }
            return switch kind {
            case .click:
                self.doClick(el: el, point: execPt, arguments: arguments, window: window, allowFront: allowFront)
            case .type: self.doType(el: el, arguments: arguments, window: window, app: app)
            case .key: self.doKey(arguments: arguments, window: window, app: app)
            case .set: self.doSet(el: el, arguments: arguments, window: window)
            case .select: self.doSelect(el: el, arguments: arguments, window: window)
            case .scroll: self.doScroll(el: el, arguments: arguments, window: window, axWindow: picked.axElement)
            case .drag:
                self.doDrag(
                    fromEl: el, fromPoint: execPt, toPoint: execToPt, arguments: arguments, window: window,
                    allowFront: allowFront)
            case .menu: self.doMenu(arguments: arguments, app: app, windowID: window.id)
            case .show: (.sent, nil, window.id)
            }
        }
        guard !app.isTerminated else {
            removeResources(for: pid)
            return Self.encode(
                ComputerReply(
                    ok: false, effect: .refused, app: appName, bundleId: bundleID, note: "\(appName) quit while acting."
                ))
        }
        if outcome.effect == .sent {
            state.withLock { $0.store.invalidatePictures(for: pid, windowID: outcome.windowID) }
            try await Task.sleep(for: Self.settlePause)
        }
        return Self.encode(
            try await captureSnapshot(
                app: app, requestedWindowID: outcome.windowID ?? targetWID, chatID: chatID,
                capturePicture: outcome.effect == .refused && x != nil, forceFull: outcome.effect == .refused,
                noteOverride: outcome.note, effect: outcome.effect, ok: outcome.effect != .refused))
    }

    // MARK: - Actions - Controls (send once, no retry ladders)

    private func doClick(
        el: AXUIElement?, point: CGPoint?, arguments: Arguments, window: OhmMacComputerWindow, allowFront: Bool
    ) -> ActResult {
        let isRight = arguments["button"]?.stringValue == "right"
        let count = min(max(arguments["count"]?.intValue ?? 1, 1), 3)
        let flags = Self.eventFlags(from: arguments["modifiers"])
        if let el, flags.isEmpty {
            let role = Self.string(el, kAXRoleAttribute) ?? ""
            if isRight, AXUIElementPerformAction(el, kAXShowMenuAction as CFString) == .success {
                return (.sent, nil, window.id)
            }
            if count == 2, AXUIElementPerformAction(el, "AXOpen" as CFString) == .success {
                return (.sent, nil, window.id)
            }
            if count == 1 {
                if AXUIElementPerformAction(el, kAXPressAction as CFString) == .success
                    || AXUIElementPerformAction(el, kAXPickAction as CFString) == .success
                    || (role == kAXRowRole && Self.set(el, kAXSelectedAttribute, kCFBooleanTrue))
                {
                    return (.sent, nil, window.id)
                }
            }
        }
        guard let clickPt = point ?? el.flatMap({ Self.frame(of: $0).map { CGPoint(x: $0.midX, y: $0.midY) } }) else {
            return (.refused, "No point or element frame available to click.", window.id)
        }
        if let reason = Self.backgroundPointRefusal(at: clickPt, in: window, allowFront: allowFront) {
            return (.refused, reason, window.id)
        }
        let bounds = window.boundsNow
        let local = CGPoint(x: clickPt.x - bounds.minX, y: clickPt.y - bounds.minY)
        for c in 1...count {
            guard
                postMouse(
                    isRight ? .rightMouseDown : .leftMouseDown, at: local, screen: clickPt, in: window, flags: flags,
                    count: c, pressure: 1, front: allowFront),
                postMouse(
                    isRight ? .rightMouseUp : .leftMouseUp, at: local, screen: clickPt, in: window, flags: flags,
                    count: c, pressure: 0, front: allowFront)
            else { return (.refused, "macOS refused to create the mouse event.", window.id) }
        }
        return (.sent, nil, window.id)
    }

    private func doType(el: AXUIElement?, arguments: Arguments, window: OhmMacComputerWindow, app: NSRunningApplication)
        -> ActResult
    {
        guard let text = arguments["text"]?.stringValue else { return (.refused, "`type` needs `text`.", window.id) }
        let replace = arguments["replace"]?.boolValue == true
        if let el {
            if Self.isSecure(el) { return (.refused, "Cannot type into a password field.", window.id) }
            _ = Self.set(el, kAXFocusedAttribute, kCFBooleanTrue)
            if replace && !text.contains(where: { $0 == "\n" || $0 == "\r\n" || $0 == "\r" || $0 == "\t" })
                && Self.set(el, kAXValueAttribute, text as CFTypeRef)
            {
                return (.sent, nil, window.id)
            }
            if replace { _ = Self.set(el, kAXValueAttribute, "" as CFTypeRef) }
        }
        if let f = Self.focusedElement(of: app), Self.isSecure(f) {
            return (.refused, "Focused field is a password field.", window.id)
        }
        Self.primeBackgroundFocus(window: window)
        var buf = ""
        for ch in text {
            if ch == "\n" || ch == "\r\n" || ch == "\r" || ch == "\t" {
                if !buf.isEmpty {
                    Self.postUnicode(buf, to: window.pid)
                    buf = ""
                }
                Self.postKeyCode(UInt16(ch == "\t" ? kVK_Tab : kVK_Return), flags: [], to: window.pid)
                if let f = Self.focusedElement(of: app), Self.isSecure(f) {
                    return (.sent, "Stopped after navigation because focus moved to a password field.", window.id)
                }
            } else {
                buf.append(ch)
            }
        }
        if !buf.isEmpty { Self.postUnicode(buf, to: window.pid) }
        return (.sent, nil, window.id)
    }

    private func doKey(arguments: Arguments, window: OhmMacComputerWindow, app: NSRunningApplication) -> ActResult {
        guard let raw = arguments["key"]?.stringValue else { return (.refused, "`key` needs `key`.", window.id) }
        if let f = Self.focusedElement(of: app), Self.isSecure(f) {
            return (.refused, "Focused field is a password field.", window.id)
        }
        guard let code = Self.keyCodes[raw.lowercased()] else { return (.refused, "Unknown key `\(raw)`.", window.id) }
        Self.primeBackgroundFocus(window: window)
        Self.postKeyCode(UInt16(code), flags: Self.eventFlags(from: arguments["modifiers"]), to: window.pid)
        return (.sent, nil, window.id)
    }

    private func doSet(el: AXUIElement?, arguments: Arguments, window: OhmMacComputerWindow) -> ActResult {
        guard let el, let value = arguments["text"]?.stringValue else {
            return (.refused, "`set` needs `ref` and `text`.", window.id)
        }
        if Self.isSecure(el) { return (.refused, "Cannot set a password field.", window.id) }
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
                    return (.sent, nil, window.id)
                }
            }
            if settable, Self.set(el, kAXValueAttribute, (wantOn ? 1 : 0) as NSNumber) {
                return (.sent, nil, window.id)
            }
            return (.refused, "Control does not accept `\(value)`.", window.id)
        }
        if let n = Double(value), !(rawVal is String) {
            if settable, Self.set(el, kAXValueAttribute, n as NSNumber) { return (.sent, nil, window.id) }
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
                    ? (.sent, nil, window.id) : (.refused, "Control did not step to `\(value)`.", window.id)
            }
        }
        if settable, Self.set(el, kAXValueAttribute, value as CFTypeRef) { return (.sent, nil, window.id) }
        if offersPress {
            guard AXUIElementPerformAction(el, kAXPressAction as CFString) == .success else {
                return (.refused, "Control did not open.", window.id)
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
                    return (.sent, nil, window.id)
                }
                let names = items.compactMap { Self.string($0, kAXTitleAttribute) }.filter { !$0.isEmpty }
                for menu in menus { AXUIElementPerformAction(menu, kAXCancelAction as CFString) }
                return (
                    .refused, "No menu item titled `\(value)`. Offers: \(names.joined(separator: ", ")).", window.id
                )
            }
            return (.sent, nil, window.id)
        }
        return (.refused, "Control does not accept `set`.", window.id)
    }

    private func doSelect(el: AXUIElement?, arguments: Arguments, window: OhmMacComputerWindow) -> ActResult {
        guard let el else { return (.refused, "`select` needs `ref`.", window.id) }
        if Self.isSecure(el) { return (.refused, "Cannot select text in a password field.", window.id) }
        if let text = arguments["text"]?.stringValue {
            guard let full = Self.string(el, kAXValueAttribute), let range = full.range(of: text) else {
                return (.refused, "Text `\(text)` not found in control.", window.id)
            }
            var nsRange = NSRange(range, in: full)
            guard let val = AXValueCreate(.cfRange, &nsRange), Self.set(el, kAXSelectedTextRangeAttribute, val) else {
                return (.refused, "Could not set selection range.", window.id)
            }
            return (.sent, nil, window.id)
        }
        return Self.set(el, kAXSelectedAttribute, kCFBooleanTrue)
            ? (.sent, nil, window.id) : (.refused, "Control cannot be selected.", window.id)
    }

    private func doScroll(
        el: AXUIElement?, arguments: Arguments, window: OhmMacComputerWindow, axWindow: AXUIElement?
    ) -> ActResult {
        guard let dir = arguments["direction"]?.stringValue.flatMap({ ComputerDirection(rawValue: $0.lowercased()) })
        else {
            if let el, AXUIElementPerformAction(el, "AXScrollToVisible" as CFString) == .success {
                return (.sent, nil, window.id)
            }
            return (.refused, "`scroll` needs `direction` or a `ref`.", window.id)
        }
        let pages = max(1, min(arguments["pages"]?.intValue ?? 1, 20))
        if dir == .top || dir == .bottom, let start = el ?? axWindow, let area = Self.scrollArea(around: start),
            let bar = Self.element(area, kAXVerticalScrollBarAttribute),
            Self.set(bar, kAXValueAttribute, (dir == .top ? 0 : 1) as NSNumber)
        {
            return (.sent, nil, window.id)
        }
        if let action = Self.pageActions[dir], let target = el ?? axWindow {
            var scrolled = false
            for _ in 0..<pages {
                if AXUIElementPerformAction(target, action as CFString) == .success { scrolled = true }
            }
            if scrolled { return (.sent, nil, window.id) }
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
            ev.location = CGPoint(x: bounds.midX, y: bounds.midY)
            ev.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: Int64(window.id))
            ev.postToPid(window.pid)
            return (.sent, nil, window.id)
        }
        return (.refused, "Could not post scroll event.", window.id)
    }

    private func doDrag(
        fromEl: AXUIElement?, fromPoint: CGPoint?, toPoint: CGPoint?, arguments: Arguments,
        window: OhmMacComputerWindow, allowFront: Bool
    ) -> ActResult {
        let bounds = window.boundsNow
        guard let start = fromPoint ?? fromEl.flatMap({ Self.frame(of: $0).map { CGPoint(x: $0.midX, y: $0.midY) } }),
            let end = toPoint
        else { return (.refused, "`drag` needs start and end points from a picture.", window.id) }
        if let reason = Self.backgroundPointRefusal(at: start, in: window, allowFront: allowFront)
            ?? Self.backgroundPointRefusal(at: end, in: window, allowFront: allowFront)
        {
            return (.refused, reason, window.id)
        }
        let (sLocal, eLocal) = (
            CGPoint(x: start.x - bounds.minX, y: start.y - bounds.minY),
            CGPoint(x: end.x - bounds.minX, y: end.y - bounds.minY)
        )
        let flags = Self.eventFlags(from: arguments["modifiers"])
        guard
            postMouse(
                .leftMouseDown, at: sLocal, screen: start, in: window, flags: flags, count: 1, pressure: 1,
                front: allowFront)
        else { return (.refused, "macOS refused drag start.", window.id) }
        for i in 1...8 {
            let t = CGFloat(i) / 8
            let p = CGPoint(x: sLocal.x + (eLocal.x - sLocal.x) * t, y: sLocal.y + (eLocal.y - sLocal.y) * t)
            let s = CGPoint(x: start.x + (end.x - start.x) * t, y: start.y + (end.y - start.y) * t)
            _ = postMouse(
                .leftMouseDragged, at: p, screen: s, in: window, flags: flags, count: 1, pressure: 1, front: allowFront)
        }
        _ = postMouse(
            .leftMouseUp, at: eLocal, screen: end, in: window, flags: flags, count: 1, pressure: 0, front: allowFront)
        return (.sent, nil, window.id)
    }

    private func doMenu(arguments: Arguments, app: NSRunningApplication, windowID: CGWindowID) -> ActResult {
        let path = arguments["path"]?.arrayValue?.compactMap(\.stringValue) ?? []
        guard !path.isEmpty,
            let bar = Self.element(AXUIElementCreateApplication(app.processIdentifier), kAXMenuBarAttribute)
        else { return (.refused, "`menu` needs `path` and a menu bar.", windowID) }
        var current = bar
        for (i, seg) in path.enumerated() {
            guard
                let match = Self.elements(current, kAXChildrenAttribute).first(where: {
                    Self.titleMatches(Self.string($0, kAXTitleAttribute), seg)
                })
            else { return (.refused, "Menu item `\(seg)` not found.", windowID) }
            if i == path.count - 1 {
                return AXUIElementPerformAction(match, kAXPressAction as CFString) == .success
                    ? (.sent, nil, windowID) : (.refused, "Menu item refused press.", windowID)
            }
            current =
                Self.elements(match, kAXChildrenAttribute).first { Self.string($0, kAXRoleAttribute) == kAXMenuRole }
                ?? match
        }
        return (.refused, "Menu path empty.", windowID)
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
            OhmMacComputerWindow.all(of: pid).map { w in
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
        if let live = try? resolveRunning(arguments) { return (live, false) }
        let (url, target) = try resolveInstalled(arguments)
        guard allowOpen else {
            throw BrowserBridgeError.scriptError(
                "\(target.app.name) is not running. Pass `open: true` on `state` to launch it in the background.")
        }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = false
        let opened: NSRunningApplication
        do { opened = try await NSWorkspace.shared.openApplication(at: url, configuration: config) } catch {
            throw BrowserBridgeError.scriptError(
                "\(target.app.name) (\(url.path)) did not open: \(error.localizedDescription)")
        }
        for _ in 0..<40 where OhmMacComputerWindow.all(of: opened.processIdentifier).isEmpty {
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
        for ax in candidates {
            if let wid = OhmMacComputerSPI.windowID(of: ax), let cg = cgWindows.first(where: { $0.id == wid }) {
                return (cg, ax)
            }
            if let f = Self.frame(of: ax), let cg = cgWindows.first(where: { near($0.bounds, f) }) { return (cg, ax) }
        }
        return (cgWindows.first, candidates.first)
    }

    func axWindowElement(for windowID: CGWindowID, pid: pid_t) -> AXUIElement? {
        NSRunningApplication(processIdentifier: pid).flatMap { resolveWindow(of: $0, requestedID: windowID).axElement }
    }

    private func walkTree(of root: AXUIElement) -> (nodes: [ComputerNode], elements: [AXUIElement], truncated: Bool) {
        var (nodes, elements, truncated) = ([ComputerNode](), [AXUIElement](), false)
        let deadline = ContinuousClock.now + .milliseconds(800)
        func visit(_ el: AXUIElement, depth: Int, path: [String]) {
            guard nodes.count < 400, depth <= 12, ContinuousClock.now < deadline else {
                truncated = true
                return
            }
            var raw: CFArray?
            guard AXUIElementCopyMultipleAttributeValues(el, Self.readAttributes as CFArray, [], &raw) == .success,
                let v = raw as? [AnyObject], v.count == Self.readAttributes.count, let role = v[0] as? String,
                !role.isEmpty
            else { return }
            let secure = role == "AXSecureTextField" || (v[1] as? String) == "AXSecureTextField"
            let name = [v[2] as? String, v[3] as? String, v[4] as? String].compactMap {
                $0?.trimmingCharacters(in: .whitespacesAndNewlines)
            }.first { !$0.isEmpty }
            let value =
                (secure || Self.valuelessRoles.contains(role))
                ? nil : Self.string(el, kAXValueAttribute).flatMap { $0.isEmpty ? nil : $0 }
            var (children, hidden) = ((v[9] as? [AXUIElement]) ?? [], 0)
            if role == kAXTableRole || role == kAXOutlineRole {
                let vis = Self.elements(el, kAXVisibleRowsAttribute)
                children = vis.isEmpty ? Self.elements(el, kAXVisibleChildrenAttribute) : vis
                let total = Self.attributeCount(el, kAXRowsAttribute)
                if total > children.count { hidden = total - children.count }
            }
            if children.count > 80 {
                hidden += children.count - 80
                children = Array(children.prefix(80))
                truncated = true
            }
            nodes.append(
                ComputerNode(
                    ref: "", depth: depth, role: role, name: name, value: value,
                    enabled: (v[5] as? NSNumber)?.boolValue, focused: (v[6] as? NSNumber)?.boolValue,
                    secure: secure ? true : nil,
                    bounds: Self.frame(position: v[7], size: v[8]).map(ComputerBounds.init),
                    parentPath: Array(path.suffix(4)), hiddenRows: hidden > 0 ? hidden : nil))
            elements.append(el)
            let nextPath = path + [name.map { "\(role):\($0.prefix(32))" } ?? role]
            for child in children {
                visit(child, depth: depth + 1, path: nextPath)
                if nodes.count >= 400 || ContinuousClock.now >= deadline {
                    truncated = true
                    break
                }
            }
        }
        visit(root, depth: 0, path: [])
        return (nodes, elements, truncated)
    }

    private func wakeLazyTreeIfNeeded(app: NSRunningApplication) -> Bool {
        let pid = app.processIdentifier
        guard !state.withLock({ $0.wokePIDs.contains(pid) }), let url = app.bundleURL else { return false }
        let isChromium =
            (Bundle(url: url)?.object(forInfoDictionaryKey: "NSPrincipalClass") as? String) == "BrowserCrApplication"
            || (try? FileManager.default.contentsOfDirectory(atPath: url.appending(path: "Contents/Frameworks").path))?
                .contains { $0.contains("Chromium") || $0.contains("Electron") || $0.hasSuffix("CEF.framework") }
                == true
        guard isChromium else { return false }
        state.withLock { _ = $0.wokePIDs.insert(pid) }
        let appEl = AXUIElementCreateApplication(pid)
        var woke = false
        for attr in ["AXManualAccessibility", "AXEnhancedUserInterface"] {
            if AXUIElementSetAttributeValue(appEl, attr as CFString, kCFBooleanTrue) == .success { woke = true }
        }
        return woke
    }

    private func resolveElement(
        ref: String, stateID: String?, chatID: UUID, app: NSRunningApplication, window: OhmMacComputerWindow,
        axWindow: AXUIElement?
    ) -> AXUIElement? {
        if let kept = state.withLock({
            $0.elements[ElementKey(agentID: chatID, pid: app.processIdentifier, windowID: window.id, ref: ref)]
        }), Self.string(kept.element, kAXRoleAttribute) != nil {
            return kept.element
        }
        guard let axWindow,
            let old = state.withLock({ s in
                (stateID.flatMap { s.store.snapshot(id: $0) }
                    ?? s.store.latest(chatID: chatID, pid: app.processIdentifier, windowID: window.id))?.nodes.first {
                        $0.ref == ref
                    }
            })
        else { return nil }
        let fresh = walkTree(of: axWindow)
        let exact = fresh.nodes.enumerated().filter { $0.element.identity == old.identity }
        if exact.count == 1 { return fresh.elements[exact[0].offset] }
        if exact.isEmpty, let name = old.name, !name.isEmpty {
            let hits = fresh.nodes.enumerated().filter { $0.element.role == old.role && $0.element.name == name }
            if hits.count == 1 { return fresh.elements[hits[0].offset] }
        }
        return nil
    }

    // MARK: - Actions - Safety & Helpers

    private static func backgroundPointRefusal(
        at screenPt: CGPoint, in window: OhmMacComputerWindow, allowFront: Bool
    ) -> String? {
        guard !allowFront else { return nil }
        let localY = screenPt.y - window.boundsNow.minY
        if localY >= 0 && localY < 28 && window.title != nil {
            return "Refused to target the window title bar in background mode."
        }
        return nil
    }

    private func weighAct(_ arguments: Arguments, app: NSRunningApplication, chatID: UUID) -> ([String], Bool) {
        guard let kindRaw = arguments["do"]?.stringValue?.lowercased(),
            let kind = BrowserComputerActKind(rawValue: kindRaw)
        else { return ([], false) }
        let requestedWID =
            arguments["windowId"]?.intValue.map(CGWindowID.init)
            ?? arguments["state"]?.stringValue.flatMap { sid in state.withLock { $0.store.snapshot(id: sid)?.windowID }
            }
        let picked = resolveWindow(of: app, requestedID: requestedWID)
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
        _ type: NSEvent.EventType, at local: CGPoint, screen: CGPoint, in window: OhmMacComputerWindow,
        flags: CGEventFlags, count: Int, pressure: Float, front: Bool
    ) -> Bool {
        let num = state.withLock { s -> Int in
            defer { s.eventNumber += 1 }
            return s.eventNumber
        }
        guard
            let ev = NSEvent.mouseEvent(
                with: type, location: OhmMacComputerWindow.eventLocation(for: local),
                modifierFlags: NSEvent.ModifierFlags(rawValue: UInt(flags.rawValue)),
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: Int(window.id), context: nil, eventNumber: num, clickCount: count, pressure: pressure)?
                .cgEvent
        else { return false }
        if front {
            ev.location = screen
            ev.post(tap: .cghidEventTap)
        } else {
            ev.postToPid(window.pid)
        }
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

    private static func isPersonActive(in app: NSRunningApplication) -> Bool {
        guard OhmMacComputerSPI.frontApp?.processIdentifier == app.processIdentifier else { return false }
        return min(
            CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .keyDown),
            CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .leftMouseDown)) < 0.7
    }

    private static func primeBackgroundFocus(window: OhmMacComputerWindow) {
        NSEvent.otherEvent(
            with: .appKitDefined, location: .zero, modifierFlags: NSEvent.ModifierFlags(rawValue: 0xc0000),
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: Int(window.id), context: nil, subtype: 1,
            data1: 0, data2: 0)?
            .cgEvent?.postToPid(window.pid)
    }

    private static func postUnicode(_ text: String, to pid: pid_t) {
        let src = CGEventSource(stateID: .privateState)
        var chunk: [UniChar] = []
        func flush() {
            guard !chunk.isEmpty else { return }
            if let d = CGEvent(keyboardEventSource: src, virtualKey: 0, keyDown: true),
                let u = CGEvent(keyboardEventSource: src, virtualKey: 0, keyDown: false)
            {
                d.keyboardSetUnicodeString(stringLength: chunk.count, unicodeString: chunk)
                u.keyboardSetUnicodeString(stringLength: chunk.count, unicodeString: chunk)
                d.postToPid(pid)
                u.postToPid(pid)
            }
            chunk.removeAll(keepingCapacity: true)
        }
        for ch in text {
            let units = Array(ch.utf16)
            if chunk.count + units.count > 20 { flush() }
            chunk.append(contentsOf: units)
        }
        flush()
    }

    private static func postKeyCode(_ code: UInt16, flags: CGEventFlags, to pid: pid_t) {
        let src = CGEventSource(stateID: .privateState)
        if let d = CGEvent(keyboardEventSource: src, virtualKey: code, keyDown: true),
            let u = CGEvent(keyboardEventSource: src, virtualKey: code, keyDown: false)
        {
            d.flags = flags
            u.flags = flags
            d.postToPid(pid)
            u.postToPid(pid)
        }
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
            frame: frame(position: v[7], size: v[8]), children: (v[9] as? [AXUIElement]) ?? [])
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
