import AppKit
import Carbon.HIToolbox
import Foundation
import OhmPageProbe
import WebKit

/// Runs agent scripts, input, and activity observation in WebKit pages using
/// native AppKit events while attached to a window and synthetic DOM events
/// while detached (reporting `trusted: false`).
@MainActor
final class WebKitPageAgents {
    // MARK: - Types

    /// O(1) bounded ring buffer for console and network telemetry entries.
    struct ActivityRing<Element> {
        private var storage: [Element?]
        private var head = 0
        private(set) var count = 0
        let capacity: Int

        init(capacity: Int) {
            self.capacity = max(1, capacity)
            self.storage = Array(repeating: nil, count: self.capacity)
        }

        /// Appends `element` in O(1), returning the evicted element when full.
        @discardableResult
        mutating func append(_ element: Element) -> Element? {
            if count < capacity {
                let index = (head + count) % capacity
                storage[index] = element
                count += 1
                return nil
            }
            let evicted = storage[head]
            storage[head] = element
            head = (head + 1) % capacity
            return evicted
        }

        func filter(_ predicate: (Element) -> Bool) -> [Element] {
            var result: [Element] = []
            result.reserveCapacity(count)
            for offset in 0..<count {
                if let item = storage[(head + offset) % capacity], predicate(item) {
                    result.append(item)
                }
            }
            return result
        }
    }

    struct Activity {
        var console = ActivityRing<PageConsoleMessage>(capacity: PageDevToolsScript.maxTelemetryEntries)
        var network = ActivityRing<PageNetworkRequest>(capacity: PageDevToolsScript.maxTelemetryEntries)
        var consoleSequence: Int64 = 0
        var networkSequence: Int64 = 0
        var consoleDropped: Int64 = 0
        var networkDropped: Int64 = 0
        var hydrationSequences: Set<Int64> = []
        var consoleStacks: [Int64: String] = [:]
        var sameOriginNetworkSequences: Set<Int64> = []
        var webVitals: [String: Double] = [:]
        var pageOrigin: String?
        private var recentErrors: [String: Date] = [:]

        func isDuplicateRecentError(_ text: String, at now: Date) -> Bool {
            guard let previous = recentErrors[text] else { return false }
            return now.timeIntervalSince(previous) < 0.5
        }

        mutating func recordRecentError(_ text: String, at now: Date) {
            if recentErrors.count >= 32 {
                recentErrors = recentErrors.filter { now.timeIntervalSince($0.value) < 2.0 }
                if recentErrors.count >= 32 { recentErrors.removeAll(keepingCapacity: true) }
            }
            recentErrors[text] = now
        }

        func matchesPageOrigin(_ urlString: String) -> Bool {
            guard let pageOrigin, let url = URL(string: urlString),
                let origin = ProbeScript.originString(for: url)
            else { return false }
            return origin.lowercased() == pageOrigin.lowercased()
        }
    }

    private struct VirtualKey {
        let keyCode: UInt16
        let characters: String
        let charactersIgnoringModifiers: String
        let extraModifiers: NSEvent.ModifierFlags

        init(
            _ keyCode: Int, _ characters: String, _ charactersIgnoringModifiers: String? = nil,
            modifiers: NSEvent.ModifierFlags = []
        ) {
            self.keyCode = UInt16(keyCode)
            self.characters = characters
            self.charactersIgnoringModifiers = charactersIgnoringModifiers ?? characters
            self.extraModifiers = modifiers
        }
    }

    // MARK: - Static Variables

    static let agentWorld = WKContentWorld.world(name: "Ohm.Agent")
    static let maximumKept = PageDevToolsScript.maxTelemetryEntries
    static let maximumText = PageDevToolsScript.maxTelemetryBytes
    private static let handlerName = "ohmAgentActivity"
    private static let loopbackHandlerName = PageDevToolsScript.loopbackHandlerName
    private static let removeUserScriptSelector = NSSelectorFromString("_removeUserScript:")
    private static let framesSelector = NSSelectorFromString("_frames:")
    private static let maxPerKeystrokeTypeLength = 32
    private static func randomDelay(_ range: ClosedRange<Int>) -> Duration { .milliseconds(Int.random(in: range)) }
    private static func clickApproachSteps() -> Int { Int.random(in: 2...4) }
    private static func clickApproachStepDelay() -> Duration { randomDelay(6...14) }
    private static func clickHoldDelay() -> Duration { randomDelay(35...75) }
    private static func multiClickGapDelay() -> Duration { randomDelay(50...95) }
    private static func keyHoldDelay() -> Duration { randomDelay(14...32) }
    private static func typeKeystrokeGapDelay() -> Duration { randomDelay(12...38) }

    private static let namedKeys: [String: VirtualKey] = {
        func fnKey(_ code: Int, _ scalar: Int, modifiers: NSEvent.ModifierFlags = .function) -> VirtualKey {
            VirtualKey(code, String(UnicodeScalar(scalar)!), modifiers: modifiers)
        }
        let arrows: NSEvent.ModifierFlags = [.numericPad, .function]
        var map: [String: VirtualKey] = [
            "Enter": VirtualKey(kVK_Return, "\r"), "Tab": VirtualKey(kVK_Tab, "\t"),
            "Escape": VirtualKey(kVK_Escape, "\u{1b}"), "Backspace": VirtualKey(kVK_Delete, "\u{7f}"),
            "Delete": fnKey(kVK_ForwardDelete, NSDeleteFunctionKey), " ": VirtualKey(kVK_Space, " "),
            "ArrowUp": fnKey(kVK_UpArrow, NSUpArrowFunctionKey, modifiers: arrows),
            "ArrowDown": fnKey(kVK_DownArrow, NSDownArrowFunctionKey, modifiers: arrows),
            "ArrowLeft": fnKey(kVK_LeftArrow, NSLeftArrowFunctionKey, modifiers: arrows),
            "ArrowRight": fnKey(kVK_RightArrow, NSRightArrowFunctionKey, modifiers: arrows),
            "Home": fnKey(kVK_Home, NSHomeFunctionKey), "End": fnKey(kVK_End, NSEndFunctionKey),
            "PageUp": fnKey(kVK_PageUp, NSPageUpFunctionKey), "PageDown": fnKey(kVK_PageDown, NSPageDownFunctionKey),
        ]
        let fKeys = [
            kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10, kVK_F11, kVK_F12,
        ]
        for (offset, code) in fKeys.enumerated() { map["F\(offset + 1)"] = fnKey(code, NSF1FunctionKey + offset) }
        return map
    }()

    private static let characterKeys: [Character: VirtualKey] = {
        var map: [Character: VirtualKey] = [
            "\r": VirtualKey(kVK_Return, "\r"),
            "\n": VirtualKey(kVK_Return, "\r"),
            "\t": VirtualKey(kVK_Tab, "\t"),
            " ": VirtualKey(kVK_Space, " "),
        ]
        let letters: [(Character, Int)] = [
            ("a", kVK_ANSI_A), ("b", kVK_ANSI_B), ("c", kVK_ANSI_C), ("d", kVK_ANSI_D), ("e", kVK_ANSI_E),
            ("f", kVK_ANSI_F), ("g", kVK_ANSI_G), ("h", kVK_ANSI_H), ("i", kVK_ANSI_I), ("j", kVK_ANSI_J),
            ("k", kVK_ANSI_K), ("l", kVK_ANSI_L), ("m", kVK_ANSI_M), ("n", kVK_ANSI_N), ("o", kVK_ANSI_O),
            ("p", kVK_ANSI_P), ("q", kVK_ANSI_Q), ("r", kVK_ANSI_R), ("s", kVK_ANSI_S), ("t", kVK_ANSI_T),
            ("u", kVK_ANSI_U), ("v", kVK_ANSI_V), ("w", kVK_ANSI_W), ("x", kVK_ANSI_X), ("y", kVK_ANSI_Y),
            ("z", kVK_ANSI_Z),
        ]
        for (lower, code) in letters {
            let lowString = String(lower)
            let upper = Character(lowString.uppercased())
            map[lower] = VirtualKey(code, lowString, lowString)
            map[upper] = VirtualKey(code, String(upper), lowString, modifiers: .shift)
        }
        let pairs: [(Int, Character, Character)] = [
            (kVK_ANSI_0, "0", ")"), (kVK_ANSI_1, "1", "!"), (kVK_ANSI_2, "2", "@"), (kVK_ANSI_3, "3", "#"),
            (kVK_ANSI_4, "4", "$"), (kVK_ANSI_5, "5", "%"), (kVK_ANSI_6, "6", "^"), (kVK_ANSI_7, "7", "&"),
            (kVK_ANSI_8, "8", "*"), (kVK_ANSI_9, "9", "("), (kVK_ANSI_Minus, "-", "_"), (kVK_ANSI_Equal, "=", "+"),
            (kVK_ANSI_LeftBracket, "[", "{"), (kVK_ANSI_RightBracket, "]", "}"), (kVK_ANSI_Backslash, "\\", "|"),
            (kVK_ANSI_Semicolon, ";", ":"), (kVK_ANSI_Quote, "'", "\""), (kVK_ANSI_Comma, ",", "<"),
            (kVK_ANSI_Period, ".", ">"), (kVK_ANSI_Slash, "/", "?"), (kVK_ANSI_Grave, "`", "~"),
        ]
        for (code, base, shifted) in pairs {
            let baseString = String(base)
            map[base] = VirtualKey(code, baseString, baseString)
            map[shifted] = VirtualKey(code, String(shifted), baseString, modifiers: .shift)
        }
        return map
    }()

    // MARK: - Variables

    private unowned let pages: WebKitEnginePages
    private let present: @MainActor (EnginePresentation) -> Void
    private var activities: [UUID: Activity] = [:]
    private var observerScripts: [UUID: WKUserScript] = [:]
    private var handlers: [UUID: WebKitAgentActivityHandler] = [:]
    private var loopbackScripts: [UUID: WKUserScript] = [:]
    private var loopbackHandlers: [UUID: WebKitAgentActivityHandler] = [:]
    private var urlObservations: [UUID: NSKeyValueObservation] = [:]
    var adHocStageIdleTimeout: Duration = .seconds(10)
    private var stages: [UUID: WebKitAgentStage] = [:]
    private var explicitStageHoldIDs: Set<UUID> = []
    /// Pages whose hold was let go while input was under way, which keep their stage until it ends.
    private var stagesEndingWithInput: Set<UUID> = []
    private var adHocStageReleaseTasks: [UUID: Task<Void, Never>] = [:]
    private var acting: [UUID: Int] = [:]
    private var lastPointerPoints: [UUID: PagePoint] = [:]
    private var nextEventNumber = 1

    private func takeEventNumber() -> Int {
        defer { nextEventNumber += 1 }
        return nextEventNumber
    }

    // MARK: - Initializers

    init(pages: WebKitEnginePages, present: @escaping @MainActor (EnginePresentation) -> Void) {
        self.pages = pages
        self.present = present
    }

    // MARK: - Actions - Native Events

    static func viewPoint(fromCSS point: PagePoint, in view: NSView) -> NSPoint {
        NSPoint(x: point.x, y: view.isFlipped ? point.y : view.bounds.height - point.y)
    }

    static func viewPoint(fromTopLeft point: CGPoint, in view: NSView, size: CGSize) -> CGPoint {
        view.isFlipped ? point : CGPoint(x: point.x, y: max(0, size.height - point.y))
    }

    static func nsModifiers(from modifiers: KeyModifiers) -> NSEvent.ModifierFlags {
        var flags: NSEvent.ModifierFlags = []
        if modifiers.contains(.shift) { flags.insert(.shift) }
        if modifiers.contains(.control) { flags.insert(.control) }
        if modifiers.contains(.option) { flags.insert(.option) }
        if modifiers.contains(.command) { flags.insert(.command) }
        return flags
    }

    static func mouseEvent(
        type: NSEvent.EventType,
        location windowPoint: NSPoint,
        in window: NSWindow,
        modifierFlags: NSEvent.ModifierFlags = [],
        clickCount: Int = 0,
        pressure: Float = 0,
        eventNumber: Int = 0
    ) -> NSEvent? {
        NSEvent.mouseEvent(
            with: type, location: windowPoint, modifierFlags: modifierFlags,
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, eventNumber: eventNumber, clickCount: clickCount, pressure: pressure)
    }

    static func keyEvent(
        type: NSEvent.EventType,
        in window: NSWindow,
        keyCode: UInt16,
        characters: String,
        charactersIgnoringModifiers: String? = nil,
        modifierFlags: NSEvent.ModifierFlags = [],
        isARepeat: Bool = false
    ) -> NSEvent? {
        NSEvent.keyEvent(
            with: type, location: .zero, modifierFlags: modifierFlags,
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, characters: characters,
            charactersIgnoringModifiers: charactersIgnoringModifiers ?? characters,
            isARepeat: isARepeat, keyCode: keyCode)
    }

    /// Builds a continuous pixel-unit scroll event anchored at `windowPoint`,
    /// leaving `phase` and `momentumPhase` empty so back-swipe never triggers.
    static func scrollEvent(
        wheelDeltaX: Double, wheelDeltaY: Double, at windowPoint: NSPoint, in window: NSWindow
    ) -> NSEvent? {
        let clampedDX = max(-2400, min(2400, wheelDeltaX))
        let clampedDY = max(-2400, min(2400, wheelDeltaY))
        guard
            let cgEvent = CGEvent(
                scrollWheelEvent2Source: CGEventSource(stateID: .privateState),
                units: .pixel, wheelCount: 2,
                wheel1: Int32(clampedDY.rounded()), wheel2: Int32(clampedDX.rounded()), wheel3: 0)
        else { return nil }
        // NSEvent(cgEvent:) with windowNumber 0 maps CGEvent location directly to locationInWindow via primary screen height.
        let mainScreenHeight = NSScreen.screens.first?.frame.height ?? CGDisplayBounds(CGMainDisplayID()).height
        cgEvent.location = CGPoint(x: windowPoint.x, y: mainScreenHeight - windowPoint.y)
        cgEvent.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        cgEvent.setIntegerValueField(.scrollWheelEventPointDeltaAxis1, value: Int64(clampedDY.rounded()))
        cgEvent.setIntegerValueField(.scrollWheelEventPointDeltaAxis2, value: Int64(clampedDX.rounded()))
        cgEvent.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: clampedDY)
        cgEvent.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2, value: clampedDX)
        let windowNumber = Int64(window.windowNumber)
        cgEvent.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: windowNumber)
        cgEvent.setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent, value: windowNumber)
        return NSEvent(cgEvent: cgEvent)
    }

    // MARK: - Actions - Scripts

    func evaluate(_ request: EvaluatePageScript) -> Bool {
        guard let page = pages.page(request.pageID) else { return false }
        let world = request.world == .page ? WKContentWorld.page : Self.agentWorld
        beginActing(in: request.pageID)
        Task { @MainActor [weak self] in
            defer { self?.endActing(in: request.pageID) }
            let answer: PageScriptEvaluated
            do {
                let value = try await page.webView.callAsyncJavaScript(
                    request.source, arguments: [:], in: nil, contentWorld: world)
                answer = PageScriptEvaluated(
                    pageID: request.pageID, evaluationID: request.evaluationID, json: Self.json(value), error: nil)
            } catch {
                answer = PageScriptEvaluated(
                    pageID: request.pageID, evaluationID: request.evaluationID, json: nil,
                    error: Self.message(of: error))
            }
            self?.present(.pageScriptEvaluated(answer))
        }
        return true
    }

    // MARK: - Actions - Frames

    /// Cross-origin frames in the page, outermost first.
    func frames(in pageID: UUID) async -> [any EnginePageFrame] {
        guard let page = pages.page(pageID), page.webView.responds(to: Self.framesSelector) else { return [] }
        let webView = page.webView
        struct Tree: @unchecked Sendable { let root: NSObject? }
        let root = await withCheckedContinuation { (continuation: CheckedContinuation<Tree, Never>) in
            let answer: @convention(block) (NSObject?) -> Void = { continuation.resume(returning: Tree(root: $0)) }
            unsafeBitCast(webView.method(for: Self.framesSelector), to: AskFrames.self)(
                webView, Self.framesSelector, answer)
        }.root
        var found: [WebKitPageFrame] = []
        func visit(_ node: NSObject, under parent: WKFrameInfo?, ancestors: [WebKitPageFrame]) {
            guard let info = node.value(forKey: "info") as? WKFrameInfo else { return }
            let origin = Self.origin(of: info)
            var nextAncestors = ancestors
            if let parent, !origin.isEmpty {
                let frame = WebKitPageFrame(
                    info: info, origin: origin, url: info.request.url?.absoluteString,
                    ancestors: ancestors, webView: webView)
                if origin != Self.origin(of: parent) { found.append(frame) }
                nextAncestors.append(frame)
            }
            for child in node.value(forKey: "childFrames") as? [NSObject] ?? [] {
                visit(child, under: info, ancestors: nextAncestors)
            }
        }
        if let root { visit(root, under: nil, ancestors: []) }
        return found
    }

    private typealias AskFrames = @convention(c) (WKWebView, Selector, @convention(block) (NSObject?) -> Void) -> Void

    private static func origin(of frame: WKFrameInfo) -> String {
        let origin = frame.securityOrigin
        guard !origin.host.isEmpty else { return "" }
        return "\(origin.protocol)://\(origin.host)" + (origin.port == 0 ? "" : ":\(origin.port)")
    }

    // MARK: - Actions - Input

    func click(_ request: ClickPage) -> Bool {
        deliverAsync(
            request.pageID, request.inputID,
            fallback: [
                "kind": "click", "x": request.point.x, "y": request.point.y, "button": request.button.rawValue,
                "count": request.count, "modifiers": request.modifiers.rawValue,
            ]
        ) { await $0.performNativeClick(request) }
    }

    func hover(_ request: HoverPage) -> Bool {
        deliverSync(
            request.pageID, request.inputID,
            fallback: ["kind": "hover", "x": request.point.x, "y": request.point.y]
        ) { page, window in
            let delivered = dispatchMouseMove(to: request.point, in: page.webView, window: window)
            if delivered { lastPointerPoints[request.pageID] = request.point }
            return delivered
        }
    }

    func scroll(_ request: ScrollPage) -> Bool {
        deliverSync(
            request.pageID, request.inputID,
            fallback: [
                "kind": "scroll", "x": request.point.x, "y": request.point.y, "dx": request.deltaX,
                "dy": request.deltaY,
            ]
        ) { page, window in
            let windowPoint = page.webView.convert(Self.viewPoint(fromCSS: request.point, in: page.webView), to: nil)
            guard
                let event = Self.scrollEvent(
                    wheelDeltaX: -request.deltaX, wheelDeltaY: -request.deltaY, at: windowPoint, in: window)
            else { return false }
            page.webView.scrollWheel(with: event)
            return true
        }
    }

    func type(_ request: TypeInPage) -> Bool {
        deliverAsync(request.pageID, request.inputID, fallback: ["kind": "type", "text": request.text]) {
            await $0.performNativeType(request)
        }
    }

    func press(_ request: PressKeyInPage) -> Bool {
        deliverAsync(
            request.pageID, request.inputID,
            fallback: [
                "kind": "key", "key": request.key.key, "code": request.key.code, "keyCode": request.key.keyCode,
                "text": request.key.text ?? "", "modifiers": request.modifiers.rawValue,
            ]
        ) { await $0.performNativePress(request) }
    }

    private func ensureStagedWindow(for page: WebKitEnginePage) -> NSWindow? {
        stages[page.id]?.ensureStaged()
        if stages[page.id] != nil {
            if !explicitStageHoldIDs.contains(page.id) { scheduleAdHocStageRelease(for: page.id) }
            return page.webView.window
        }
        if let window = page.webView.window { return window }
        let size = page.webView.bounds.size
        let stageSize =
            size.width >= 320 && size.height >= 240 ? size : CGSize(width: 1280, height: 800)
        let stage = WebKitAgentStage(for: page.webView, size: stageSize)
        stages[page.id] = stage
        stage.ensureStaged()
        if !explicitStageHoldIDs.contains(page.id) { scheduleAdHocStageRelease(for: page.id) }
        return page.webView.window
    }

    private func deliverSync(
        _ pageID: UUID, _ inputID: UUID, fallback: [String: Any],
        action: (WebKitEnginePage, NSWindow) -> Bool
    ) -> Bool {
        guard let page = pages.page(pageID) else { return false }
        guard let window = ensureStagedWindow(for: page) else { return synthesize(pageID, inputID, fallback) }
        beginActing(in: pageID)
        defer { endActing(in: pageID) }
        let delivered = action(page, window)
        reportInput(pageID, inputID, delivered: delivered, trusted: delivered)
        return true
    }

    private func deliverAsync(
        _ pageID: UUID, _ inputID: UUID, fallback: [String: Any],
        action: @escaping @MainActor (WebKitPageAgents) async -> Bool
    ) -> Bool {
        guard let page = pages.page(pageID) else { return false }
        guard ensureStagedWindow(for: page) != nil else { return synthesize(pageID, inputID, fallback) }
        beginActing(in: pageID)
        Task { @MainActor [weak self] in
            defer { self?.endActing(in: pageID) }
            guard let self else { return }
            let delivered = await action(self)
            reportInput(pageID, inputID, delivered: delivered, trusted: delivered)
        }
        return true
    }

    private func reportInput(_ pageID: UUID, _ inputID: UUID, delivered: Bool, trusted: Bool) {
        let result = PageInputDelivered(pageID: pageID, inputID: inputID, delivered: delivered, trusted: trusted)
        present(.pageInputDelivered(result))
    }

    static func shouldRestoreResponder(_ responder: NSResponder?, for webView: NSView, in window: NSWindow) -> Bool {
        guard window.isVisible, let responder, responder !== webView else { return false }
        guard let view = responder as? NSView else { return responder === window }
        return view.window === window && !view.isDescendant(of: webView)
    }

    private func performNativeClick(_ request: ClickPage) async -> Bool {
        guard let page = pages.page(request.pageID), let initialWindow = page.webView.window else { return false }
        let webView = page.webView
        let bounds = webView.bounds.size
        let start =
            lastPointerPoints[request.pageID]
            ?? PagePoint(
                x: max(0, min(bounds.width, request.point.x - 12)),
                y: max(0, min(bounds.height, request.point.y - 8)))
        let approachSteps = Self.clickApproachSteps()
        for step in 1...approachSteps {
            guard let window = webView.window else { return false }
            let fraction = Double(step) / Double(approachSteps)
            let point = PagePoint(
                x: start.x + (request.point.x - start.x) * fraction,
                y: start.y + (request.point.y - start.y) * fraction)
            _ = dispatchMouseMove(to: point, in: webView, window: window)
            if step < approachSteps { try? await Task.sleep(for: Self.clickApproachStepDelay()) }
        }
        lastPointerPoints[request.pageID] = request.point
        guard let window = webView.window ?? (initialWindow.isVisible ? initialWindow : nil) else { return false }
        let previousResponder = window.firstResponder
        let restoresResponder = Self.shouldRestoreResponder(previousResponder, for: webView, in: window)
        if window.firstResponder !== webView { window.makeFirstResponder(webView) }
        defer {
            if restoresResponder, let previousResponder,
                window.firstResponder === webView
                    || ((window.firstResponder as? NSView)?.isDescendant(of: webView) ?? false)
            {
                window.makeFirstResponder(previousResponder)
            }
        }
        let windowPoint = webView.convert(Self.viewPoint(fromCSS: request.point, in: webView), to: nil)
        let modifiers = Self.nsModifiers(from: request.modifiers)
        let (downType, upType): (NSEvent.EventType, NSEvent.EventType) =
            switch request.button {
            case .primary: (.leftMouseDown, .leftMouseUp)
            case .secondary: (.rightMouseDown, .rightMouseUp)
            case .middle: (.otherMouseDown, .otherMouseUp)
            }
        let count = max(1, request.count)
        func send(_ type: NSEvent.EventType, pressure: Float, click: Int, eventNumber: Int) -> Bool {
            guard let activeWindow = webView.window,
                let event = Self.mouseEvent(
                    type: type, location: windowPoint, in: activeWindow, modifierFlags: modifiers,
                    clickCount: click, pressure: pressure, eventNumber: eventNumber)
            else { return false }
            Self.deliverMouse(event, to: webView, button: request.button)
            return true
        }
        for click in 1...count {
            let eventNumber = takeEventNumber()
            guard send(downType, pressure: 1, click: click, eventNumber: eventNumber) else { return false }
            try? await Task.sleep(for: Self.clickHoldDelay())
            guard send(upType, pressure: 0, click: click, eventNumber: eventNumber) else { return false }
            if click < count { try? await Task.sleep(for: Self.multiClickGapDelay()) }
        }
        return true
    }

    private func performNativeType(_ request: TypeInPage) async -> Bool {
        guard let page = pages.page(request.pageID), page.webView.window != nil else { return false }
        let webView = page.webView
        if request.text.isEmpty { return true }
        let isShortASCII =
            request.text.count <= Self.maxPerKeystrokeTypeLength
            && request.text.allSatisfy { $0.isASCII && (($0 >= " " && $0 <= "~") || "\n\r\t".contains($0)) }
        if isShortASCII {
            for (index, character) in request.text.enumerated() {
                guard let activeWindow = webView.window, let key = Self.characterKeys[character],
                    await dispatchVirtualKey(key, modifiers: key.extraModifiers, in: webView, window: activeWindow)
                else { return false }
                if index + 1 < request.text.count { try? await Task.sleep(for: Self.typeKeystrokeGapDelay()) }
            }
            return true
        }
        guard let inputClient = webView as? NSTextInputClient else { return false }
        inputClient.insertText(request.text, replacementRange: NSRange(location: NSNotFound, length: 0))
        return true
    }

    private func performNativePress(_ request: PressKeyInPage) async -> Bool {
        guard let page = pages.page(request.pageID), let window = page.webView.window else { return false }
        let key =
            Self.virtualKey(for: request.key)
            ?? VirtualKey(0, request.key.text ?? request.key.key, request.key.text ?? request.key.key)
        let modifiers = Self.nsModifiers(from: request.modifiers).union(key.extraModifiers)
        return await dispatchVirtualKey(key, modifiers: modifiers, in: page.webView, window: window)
    }

    private func dispatchVirtualKey(
        _ key: VirtualKey, modifiers: NSEvent.ModifierFlags, in webView: WKWebView, window: NSWindow
    ) async -> Bool {
        guard send(.keyDown, key, modifiers: modifiers, to: webView, in: window) else { return false }
        try? await Task.sleep(for: Self.keyHoldDelay())
        guard let upWindow = webView.window else { return false }
        _ = send(.keyUp, key, modifiers: modifiers, to: webView, in: upWindow)
        return true
    }

    private func send(
        _ type: NSEvent.EventType, _ key: VirtualKey, modifiers: NSEvent.ModifierFlags, isRepeat: Bool = false,
        to webView: WKWebView, in window: NSWindow
    ) -> Bool {
        guard
            let event = Self.keyEvent(
                type: type, in: window, keyCode: key.keyCode, characters: key.characters,
                charactersIgnoringModifiers: key.charactersIgnoringModifiers, modifierFlags: modifiers,
                isARepeat: isRepeat)
        else { return false }
        if type == .keyUp {
            webView.keyUp(with: event)
        } else if !modifiers.contains(.command) || !webView.performKeyEquivalent(with: event) {
            webView.keyDown(with: event)
        }
        return true
    }

    private func dispatchMouseMove(to point: PagePoint, in webView: WKWebView, window: NSWindow) -> Bool {
        let windowPoint = webView.convert(Self.viewPoint(fromCSS: point, in: webView), to: nil)
        guard
            let event = Self.mouseEvent(
                type: .mouseMoved, location: windowPoint, in: window, eventNumber: takeEventNumber())
        else { return false }
        webView.mouseMoved(with: event)
        return true
    }

    private static func deliverMouse(_ event: NSEvent, to webView: WKWebView, button: PointerButton) {
        switch (button, event.type) {
        case (.primary, .leftMouseDown): webView.mouseDown(with: event)
        case (.primary, .leftMouseUp): webView.mouseUp(with: event)
        case (.secondary, .rightMouseDown): webView.rightMouseDown(with: event)
        case (.secondary, .rightMouseUp): webView.rightMouseUp(with: event)
        case (.middle, .otherMouseDown): webView.otherMouseDown(with: event)
        case (.middle, .otherMouseUp): webView.otherMouseUp(with: event)
        default: break
        }
    }

    private static func virtualKey(for key: PageKey) -> VirtualKey? {
        if let named = namedKeys[key.key] { return named }
        guard key.key.count == 1, let character = key.key.first else { return nil }
        return characterKeys[character]
    }

    // MARK: - Actions - Live Input

    /// The window a person's own input reaches page `pageID` in from afar, staged first when none of theirs shows it.
    func liveInputWindow(for pageID: UUID) -> NSWindow? {
        pages.page(pageID).flatMap(ensureStagedWindow)
    }

    /// Sends one edge of a key a person presses from afar. An agent's press is held for a moment, but theirs took its
    /// own time already, so nothing waits here.
    func sendLiveKey(
        _ type: NSEvent.EventType, _ key: PageKey, modifiers: KeyModifiers, isRepeat: Bool = false, to pageID: UUID
    ) -> Bool {
        guard let page = pages.page(pageID), let window = ensureStagedWindow(for: page),
            let virtual = Self.virtualKey(for: key)
        else { return false }
        beginActing(in: pageID)
        defer { endActing(in: pageID) }
        return send(
            type, virtual, modifiers: Self.nsModifiers(from: modifiers).union(virtual.extraModifiers),
            isRepeat: isRepeat, to: page.webView, in: window)
    }

    /// Types what a person typed from afar as keys, or answers false for what only goes in as text.
    ///
    /// WebKit puts keys in a queue and text in at once, so text sent as text would pass the Delete pressed before it.
    /// An input method on this Mac would compose the keys anew, so text stays text while one is in use.
    func typeLive(_ text: String, to pageID: UUID) -> Bool {
        guard text.count <= Self.maxPerKeystrokeTypeLength, !text.contains(where: Self.isControl),
            Self.usesPlainKeyboardLayout, let page = pages.page(pageID), let window = ensureStagedWindow(for: page)
        else { return false }
        beginActing(in: pageID)
        defer { endActing(in: pageID) }
        for character in text {
            // Only letters, digits and spaces have the same key on every layout, and never a dead one.
            let isPlain = character.isASCII && (character.isLetter || character.isNumber || character == " ")
            let key = (isPlain ? Self.characterKeys[character] : nil) ?? VirtualKey(0, String(character))
            for type in [NSEvent.EventType.keyDown, .keyUp] {
                _ = send(type, key, modifiers: key.extraModifiers, to: page.webView, in: window)
            }
        }
        return true
    }

    private static func isControl(_ character: Character) -> Bool {
        character.unicodeScalars.contains { $0.properties.generalCategory == .control }
    }

    private static var usesPlainKeyboardLayout: Bool {
        guard let source = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(),
            let type = TISGetInputSourceProperty(source, kTISPropertyInputSourceType)
        else { return false }
        return Unmanaged<CFString>.fromOpaque(type).takeUnretainedValue() == kTISTypeKeyboardLayout
    }

    // MARK: - Actions - Activity

    func observe(_ request: ObservePageActivity) -> Bool {
        guard let page = pages.page(request.pageID) else { return false }
        guard request.observing else {
            stopObserving(page)
            return true
        }
        guard page.ownsUserContentController else { return false }
        let controller = page.webView.configuration.userContentController
        if activities[request.pageID] == nil {
            var activity = Activity()
            activity.pageOrigin = page.webView.url.flatMap(ProbeScript.originString(for:))
            activities[request.pageID] = activity
        }
        if handlers[request.pageID] == nil {
            let handler = WebKitAgentActivityHandler(pageID: request.pageID, webView: page.webView) {
                [weak self] pageID, message in
                self?.keep(message, for: pageID)
            }
            handlers[request.pageID] = handler
            controller.add(handler, contentWorld: Self.agentWorld, name: Self.handlerName)
        }
        if observerScripts[request.pageID] == nil {
            let script = WKUserScript(
                source: Self.observerSource, injectionTime: .atDocumentStart, forMainFrameOnly: true,
                in: Self.agentWorld)
            observerScripts[request.pageID] = script
            controller.addUserScript(script)
            page.webView.evaluateJavaScript(Self.observerSource, in: nil, in: Self.agentWorld) { _ in }
        }
        if urlObservations[request.pageID] == nil {
            let pageID = request.pageID
            urlObservations[pageID] = page.webView.observe(\.url, options: [.new]) { [weak self, weak page] _, _ in
                Task { @MainActor [weak self, weak page] in
                    // The page may have stopped being observed since its address changed.
                    guard let self, let page, self.urlObservations[pageID] != nil else { return }
                    self.activities[pageID]?.pageOrigin = page.webView.url.flatMap(ProbeScript.originString(for:))
                    self.syncLoopbackTelemetry(for: page)
                }
            }
        }
        syncLoopbackTelemetry(for: page)
        return true
    }

    func console(_ request: ReadPageConsole) -> PageConsoleLog {
        let activity = activities[request.pageID] ?? Activity()
        return PageConsoleLog(
            messages: activity.console.filter { $0.sequence > request.after }, dropped: activity.consoleDropped)
    }

    func network(_ request: ReadPageNetwork) -> PageNetworkLog {
        let activity = activities[request.pageID] ?? Activity()
        return PageNetworkLog(
            requests: activity.network.filter { $0.sequence > request.after }, dropped: activity.networkDropped)
    }

    /// Passive LCP/CLS Web Vitals recorded on a loopback dev page.
    func webVitals(for pageID: UUID) -> [String: Double] {
        activities[pageID]?.webVitals ?? [:]
    }

    // MARK: - Actions - Rendering

    func hold(_ request: HoldPageRendering) -> Bool {
        guard request.held else {
            explicitStageHoldIDs.remove(request.pageID)
            adHocStageReleaseTasks.removeValue(forKey: request.pageID)?.cancel()
            if isActing(in: request.pageID), stages[request.pageID] != nil {
                stagesEndingWithInput.insert(request.pageID)
            } else {
                stages.removeValue(forKey: request.pageID)?.end()
            }
            return pages.page(request.pageID) != nil
        }
        guard let page = pages.page(request.pageID), request.width >= 1, request.height >= 1 else { return false }
        explicitStageHoldIDs.insert(request.pageID)
        stagesEndingWithInput.remove(request.pageID)
        adHocStageReleaseTasks.removeValue(forKey: request.pageID)?.cancel()
        if stages[request.pageID] == nil {
            stages[request.pageID] = WebKitAgentStage(
                for: page.webView, size: CGSize(width: request.width, height: request.height))
        }
        return true
    }

    @discardableResult
    func configureStage(for pageID: UUID, size: CGSize?, appearance: NSAppearance?) -> Bool {
        guard let stage = stages[pageID] else { return false }
        stage.configure(size: size, appearance: appearance)
        return true
    }

    @discardableResult
    static func configureStage(for view: NSView, size: CGSize?, appearance: NSAppearance?) -> Bool {
        WebKitAgentStage.configure(for: view, size: size, appearance: appearance)
    }

    func hasStage(for pageID: UUID) -> Bool { stages[pageID] != nil }

    func leave(_ page: WebKitEnginePage) {
        explicitStageHoldIDs.remove(page.id)
        stagesEndingWithInput.remove(page.id)
        adHocStageReleaseTasks.removeValue(forKey: page.id)?.cancel()
        stages.removeValue(forKey: page.id)?.end()
        stopObserving(page)
        lastPointerPoints.removeValue(forKey: page.id)
    }

    private func scheduleAdHocStageRelease(for pageID: UUID) {
        adHocStageReleaseTasks.removeValue(forKey: pageID)?.cancel()
        let timeout = adHocStageIdleTimeout
        adHocStageReleaseTasks[pageID] = Task { @MainActor [weak self] in
            try? await Task.sleep(for: timeout)
            guard let self, !Task.isCancelled else { return }
            self.adHocStageReleaseTasks.removeValue(forKey: pageID)
            guard !self.explicitStageHoldIDs.contains(pageID) else { return }
            guard self.acting[pageID] == nil else { return }
            self.stages.removeValue(forKey: pageID)?.end()
        }
    }

    // MARK: - Actions - Acting

    func isActing(in pageID: UUID) -> Bool { acting[pageID] != nil }

    private func beginActing(in pageID: UUID) { acting[pageID, default: 0] += 1 }

    /// Keep acting briefly so popups opened right after input stay backgrounded.
    private func endActing(in pageID: UUID) {
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard let self, let count = acting[pageID] else { return }
            acting[pageID] = count > 1 ? count - 1 : nil
            guard acting[pageID] == nil else { return }
            if stagesEndingWithInput.remove(pageID) != nil {
                adHocStageReleaseTasks.removeValue(forKey: pageID)?.cancel()
                stages.removeValue(forKey: pageID)?.end()
            } else if stages[pageID] != nil, !explicitStageHoldIDs.contains(pageID) {
                scheduleAdHocStageRelease(for: pageID)
            }
        }
    }

    // MARK: - Mutators

    private func stopObserving(_ page: WebKitEnginePage) {
        urlObservations.removeValue(forKey: page.id)?.invalidate()
        tearDownLoopbackTelemetry(for: page)
        activities[page.id] = nil
        let handler = handlers.removeValue(forKey: page.id)
        handler?.stop()
        let script = observerScripts.removeValue(forKey: page.id)
        guard page.ownsUserContentController else { return }
        let controller = page.webView.configuration.userContentController
        if handler != nil {
            controller.removeScriptMessageHandler(forName: Self.handlerName, contentWorld: Self.agentWorld)
        }
        if let script { Self.removeUserScript(script, from: controller) }
    }

    /// Installs `.page`-world dev telemetry strictly on loopback dev origins (never on normal websites or Private tabs).
    private func syncLoopbackTelemetry(for page: WebKitEnginePage) {
        guard page.ownsUserContentController else { return }
        let shouldInstall = !page.isPrivate && PageDevToolsScript.isLoopbackDevOrigin(page.webView.url)
        guard shouldInstall else {
            tearDownLoopbackTelemetry(for: page)
            return
        }
        let controller = page.webView.configuration.userContentController
        if loopbackHandlers[page.id] == nil {
            let handler = WebKitAgentActivityHandler(
                pageID: page.id, webView: page.webView, requiresLoopbackOrigin: true
            ) { [weak self] pageID, message in
                self?.keep(message, for: pageID)
            }
            loopbackHandlers[page.id] = handler
            controller.add(handler, contentWorld: .page, name: Self.loopbackHandlerName)
        }
        if loopbackScripts[page.id] == nil {
            let source = PageDevToolsScript.devTelemetryScript(handlerName: Self.loopbackHandlerName)
            let script = WKUserScript(
                source: source, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .page)
            loopbackScripts[page.id] = script
            controller.addUserScript(script)
            page.webView.evaluateJavaScript(source, in: nil, in: .page) { _ in }
        }
    }

    private func tearDownLoopbackTelemetry(for page: WebKitEnginePage) {
        let handler = loopbackHandlers.removeValue(forKey: page.id)
        handler?.stop()
        let script = loopbackScripts.removeValue(forKey: page.id)
        if handler != nil || script != nil {
            page.webView.evaluateJavaScript(
                PageDevToolsScript.devTelemetryTeardownScript(), in: nil, in: .page
            ) { _ in }
        }
        guard page.ownsUserContentController else { return }
        let controller = page.webView.configuration.userContentController
        if handler != nil {
            controller.removeScriptMessageHandler(forName: Self.loopbackHandlerName, contentWorld: .page)
        }
        if let script { Self.removeUserScript(script, from: controller) }
    }

    private static func removeUserScript(_ script: WKUserScript, from controller: WKUserContentController) {
        if controller.responds(to: removeUserScriptSelector) {
            controller.perform(removeUserScriptSelector, with: script)
            return
        }
        let others = controller.userScripts.filter { $0 !== script }
        controller.removeAllUserScripts()
        let kept = controller.userScripts
        for candidate in others where !kept.contains(where: { $0 === candidate }) {
            controller.addUserScript(candidate)
        }
    }

    private func synthesize(_ pageID: UUID, _ inputID: UUID, _ input: [String: Any]) -> Bool {
        guard let page = pages.page(pageID) else { return false }
        beginActing(in: pageID)
        Task { @MainActor [weak self] in
            defer { self?.endActing(in: pageID) }
            let delivered =
                (try? await page.webView.callAsyncJavaScript(
                    Self.inputSource, arguments: ["input": input], in: nil, contentWorld: Self.agentWorld))
                as? Bool ?? false
            self?.reportInput(pageID, inputID, delivered: delivered, trusted: false)
        }
        return true
    }

    private func keep(_ message: WebKitAgentActivityMessage, for pageID: UUID) {
        guard var activity = activities[pageID] else { return }
        message.kind.keep(message, in: &activity)
        activities[pageID] = activity
    }

    // MARK: - Actions - Values

    private static func json(_ value: Any?) -> String {
        guard let value, !(value is NSNull) else { return "null" }
        let safe = JSONSerialization.isValidJSONObject([value]) ? value : sanitizeJSONValue(value)
        guard !(safe is NSNull), JSONSerialization.isValidJSONObject([safe]),
            let data = try? JSONSerialization.data(withJSONObject: safe, options: [.fragmentsAllowed])
        else { return "null" }
        return String(decoding: data, as: UTF8.self)
    }

    private static func sanitizeJSONValue(_ value: Any) -> Any {
        if let number = value as? NSNumber {
            // Preserve booleans cleanly; reject NaN/Infinity floats that crash NSJSONSerialization.
            if CFGetTypeID(number) == CFBooleanGetTypeID() { return number }
            return number.doubleValue.isFinite ? number : NSNull()
        }
        if let array = value as? [Any] {
            return array.map(sanitizeJSONValue)
        }
        if let dict = value as? [String: Any] {
            var cleaned: [String: Any] = [:]
            cleaned.reserveCapacity(dict.count)
            for (key, item) in dict { cleaned[key] = sanitizeJSONValue(item) }
            return cleaned
        }
        if value is String || value is NSNull { return value }
        return NSNull()
    }

    private static func message(of error: any Error) -> String {
        let info = (error as NSError).userInfo
        let message = info["WKJavaScriptExceptionMessage"] as? String ?? error.localizedDescription
        return String(message.prefix(maximumText))
    }

    // MARK: - Static Variables - Scripts

    private static let inputSource = #"""
        const modifiers = input.modifiers || 0;
        const keys = { shiftKey: !!(modifiers & 1), ctrlKey: !!(modifiers & 2), altKey: !!(modifiers & 4), metaKey: !!(modifiers & 8) };
        const pointer = (type, target, extra) => target.dispatchEvent(new (type.startsWith("pointer") ? PointerEvent : MouseEvent)(type, {
          bubbles: true, cancelable: true, composed: true, view: window, clientX: input.x, clientY: input.y, ...keys, ...extra }));
        const focusable = (element) => element.closest("input, textarea, select, button, a[href], [tabindex], [contenteditable=''], [contenteditable='true']");
        const editable = (element) => element && (element.isContentEditable || element.tagName === "TEXTAREA" ||
          (element.tagName === "INPUT" && !["button", "checkbox", "radio", "submit", "reset", "file", "image", "range", "color"].includes(element.type)));
        const insert = (element, text) => {
          if (element.isContentEditable) return document.execCommand("insertText", false, text);
          const prototype = element.tagName === "TEXTAREA" ? HTMLTextAreaElement.prototype : HTMLInputElement.prototype;
          const setter = Object.getOwnPropertyDescriptor(prototype, "value").set;
          const start = element.selectionStart ?? element.value.length;
          const end = element.selectionEnd ?? element.value.length;
          if (!element.dispatchEvent(new InputEvent("beforeinput", { bubbles: true, cancelable: true, inputType: "insertText", data: text }))) return true;
          setter.call(element, element.value.slice(0, start) + text + element.value.slice(end));
          try { element.setSelectionRange(start + text.length, start + text.length); } catch {}
          element.dispatchEvent(new InputEvent("input", { bubbles: true, inputType: "insertText", data: text }));
          return true;
        };
        switch (input.kind) {
        case "click": {
          const target = document.elementFromPoint(input.x, input.y);
          if (!target) return false;
          const button = input.button === 1 ? 2 : input.button === 2 ? 1 : 0;
          pointer("pointerover", target); pointer("mouseover", target); pointer("pointermove", target); pointer("mousemove", target);
          for (let click = 1; click <= input.count; click++) {
            pointer("pointerdown", target, { button, buttons: 1, detail: click });
            pointer("mousedown", target, { button, buttons: 1, detail: click });
            if (click === 1) focusable(target)?.focus?.();
            pointer("pointerup", target, { button, detail: click });
            pointer("mouseup", target, { button, detail: click });
            if (button === 0) pointer("click", target, { button, detail: click });
            else if (button === 2) pointer("contextmenu", target, { button, detail: click });
          }
          if (input.count === 2 && button === 0) pointer("dblclick", target, { button, detail: 2 });
          return true;
        }
        case "hover": {
          const target = document.elementFromPoint(input.x, input.y);
          if (!target) return false;
          pointer("pointerover", target); pointer("mouseover", target); pointer("pointermove", target); pointer("mousemove", target);
          return true;
        }
        case "scroll": {
          let target = document.elementFromPoint(input.x, input.y);
          while (target && target !== document.documentElement) {
            const style = getComputedStyle(target);
            if ((target.scrollHeight > target.clientHeight && /(auto|scroll)/.test(style.overflowY)) ||
                (target.scrollWidth > target.clientWidth && /(auto|scroll)/.test(style.overflowX))) break;
            target = target.parentElement;
          }
          (target && target !== document.documentElement ? target : (document.scrollingElement || document.documentElement)).scrollBy(input.dx, input.dy);
          return true;
        }
        case "type": {
          const target = document.activeElement;
          return editable(target) ? insert(target, input.text) : false;
        }
        case "key": {
          const target = document.activeElement || document.body;
          const init = { key: input.key, code: input.code, keyCode: input.keyCode, which: input.keyCode, bubbles: true, cancelable: true, composed: true, ...keys };
          const proceeds = target.dispatchEvent(new KeyboardEvent("keydown", init));
          if (proceeds && input.text) target.dispatchEvent(new KeyboardEvent("keypress", init));
          if (proceeds) {
            if (input.key === "Enter" && target.form && target.tagName === "INPUT") target.form.requestSubmit();
            else if (input.key === "Enter" && target.matches?.("a[href], button")) target.click();
            else if (input.key === "Backspace" && editable(target) && !target.isContentEditable) {
              const start = target.selectionStart ?? target.value.length;
              const end = target.selectionEnd ?? target.value.length;
              const from = start === end ? Math.max(0, start - 1) : start;
              Object.getOwnPropertyDescriptor(target.tagName === "TEXTAREA" ? HTMLTextAreaElement.prototype : HTMLInputElement.prototype, "value").set
                .call(target, target.value.slice(0, from) + target.value.slice(end));
              target.dispatchEvent(new InputEvent("input", { bubbles: true, inputType: "deleteContentBackward" }));
            } else if (input.key === "Tab") {
              const order = [...document.querySelectorAll("input, textarea, select, button, a[href], [tabindex]:not([tabindex='-1'])")]
                .filter((element) => !element.disabled && element.getClientRects().length);
              const next = order[(order.indexOf(target) + (keys.shiftKey ? order.length - 1 : 1)) % order.length];
              next?.focus();
            } else if (input.text && editable(target)) insert(target, input.text);
          }
          target.dispatchEvent(new KeyboardEvent("keyup", init));
          return true;
        }
        }
        return false;
        """#

    private static let observerSource = #"""
        (() => {
          if (globalThis.__ohmAgentObserverInstalled) return;
          globalThis.__ohmAgentObserverInstalled = true;
          const post = (message) => { try { webkit.messageHandlers.ohmAgentActivity.postMessage(message); } catch {} };
          addEventListener("error", (event) => post({ kind: "console", level: "error", text: String(event.message), source: event.filename || null, line: event.lineno || 0 }));
          addEventListener("unhandledrejection", (event) => post({ kind: "console", level: "error", text: "Uncaught (in promise) " + String(event.reason?.message ?? event.reason) }));
          const report = (entries) => {
            for (const entry of entries) {
              post({ kind: "network", url: entry.name, type: entry.initiatorType, status: entry.responseStatus || 0,
                     duration: entry.duration, bytes: entry.transferSize || 0, start: performance.timeOrigin + entry.startTime });
            }
          };
          try { report(performance.getEntriesByType("navigation")); } catch {}
          try { new PerformanceObserver((list) => report(list.getEntries())).observe({ type: "resource", buffered: true }); } catch {}
        })();
        """#
}

private struct WebKitPageFrame: EnginePageFrame {
    let info: WKFrameInfo
    let origin: String
    let url: String?
    let ancestors: [any EnginePageFrame]
    weak var webView: WKWebView?

    func evaluate(_ source: String) async throws -> Any? {
        try await webView?.callAsyncJavaScript(
            source, arguments: [:], in: info, contentWorld: WebKitPageAgents.agentWorld)
    }
}
