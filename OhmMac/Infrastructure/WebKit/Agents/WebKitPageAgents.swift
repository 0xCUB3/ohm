import AppKit
import Carbon.HIToolbox
import Foundation
import WebKit

/// What an agent the person allowed does in WebKit's pages. Its scripts run
/// in a content world of their own, which neither the page nor Ohm's
/// bridges see, or in the page's world when the person lets agents run
/// scripts there. Input is delivered directly to the page's `WKWebView`
/// through native AppKit events (`NSEvent` / `NSTextInputClient`) when the
/// view sits in a window, falling back to synthetic DOM events only while
/// detached (always reporting `trusted: false`). Activity observation runs
/// in the isolated agent world without modifying the page's `console`.
@MainActor
final class WebKitPageAgents {
    // MARK: - Types

    /// What an agent watching one page kept of its activity.
    struct Activity {
        var console: [PageConsoleMessage] = []
        var network: [PageNetworkRequest] = []
        var consoleSequence: Int64 = 0
        var networkSequence: Int64 = 0
        var consoleDropped: Int64 = 0
        var networkDropped: Int64 = 0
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

    /// The world agents' scripts and activity observer run in.
    static let agentWorld = WKContentWorld.world(name: "Ohm.Agent")
    /// The most console messages and requests a page keeps.
    static let maximumKept = 500
    static let maximumText = 4096
    private static let handlerName = "ohmAgentActivity"
    private static let removeUserScriptSelector = NSSelectorFromString("_removeUserScript:")
    private static let maxPerKeystrokeTypeLength = 32
    private static let clickApproachSteps = 2
    private static let clickApproachStepDelay: Duration = .milliseconds(3)
    private static let clickHoldDelay: Duration = .milliseconds(10)
    private static let multiClickGapDelay: Duration = .milliseconds(12)
    private static let keyHoldDelay: Duration = .milliseconds(3)
    private static let typeKeystrokeGapDelay: Duration = .milliseconds(1)

    // MARK: - Variables

    private unowned let pages: WebKitEnginePages
    private let present: @MainActor (EnginePresentation) -> Void
    /// The activity each watched page kept, by page.
    private var activities: [UUID: Activity] = [:]
    /// The activity observer user script currently installed per page.
    private var observerScripts: [UUID: WKUserScript] = [:]
    private var handlers: [UUID: WebKitAgentActivityHandler] = [:]
    /// Where each page an agent holds lives while no window shows it.
    private var stages: [UUID: WebKitAgentStage] = [:]
    /// How many of an agent's scripts and inputs run in each page now, or ended a moment ago.
    private var acting: [UUID: Int] = [:]
    /// Last CSS viewport point delivered by pointer input for each page.
    private var lastPointerPoints: [UUID: PagePoint] = [:]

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

    /// Builds a pixel-unit continuous scroll `NSEvent` anchored to `windowPoint` in `window`.
    /// Uses Quartz/AppKit wheel sign (negative `wheelDeltaY` scrolls down, negative `wheelDeltaX` scrolls right)
    /// and leaves `phase` / `momentumPhase` empty so `BrowserDesktopWebView` never starts back-swipe tracking.
    static func scrollEvent(
        wheelDeltaX: Double, wheelDeltaY: Double, at windowPoint: NSPoint, in window: NSWindow
    ) -> NSEvent? {
        let clampedDX = max(-2400, min(2400, wheelDeltaX))
        let clampedDY = max(-2400, min(2400, wheelDeltaY))
        guard
            let cgEvent = CGEvent(
                scrollWheelEvent2Source: CGEventSource(stateID: .privateState),
                units: .pixel,
                wheelCount: 2,
                wheel1: Int32(clampedDY.rounded()),
                wheel2: Int32(clampedDX.rounded()),
                wheel3: 0)
        else { return nil }
        // `NSEvent(cgEvent:)` leaves `windowNumber` at 0 for synthesized private-source events,
        // so AppKit reads `locationInWindow` straight from `cgEvent.location` flipped against the
        // primary screen height. Store `windowPoint` there so `webView.convert(event.locationInWindow, from: nil)`
        // always hits the intended viewport point even on secondary displays or offset windows.
        let mainScreenHeight = NSScreen.screens.first?.frame.height ?? CGDisplayBounds(CGMainDisplayID()).height
        cgEvent.location = CGPoint(x: windowPoint.x, y: mainScreenHeight - windowPoint.y)
        cgEvent.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        cgEvent.setIntegerValueField(.scrollWheelEventPointDeltaAxis1, value: Int64(clampedDY.rounded()))
        cgEvent.setIntegerValueField(.scrollWheelEventPointDeltaAxis2, value: Int64(clampedDX.rounded()))
        cgEvent.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: clampedDY)
        cgEvent.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2, value: clampedDX)
        cgEvent.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: Int64(window.windowNumber))
        cgEvent.setIntegerValueField(
            .mouseEventWindowUnderMousePointerThatCanHandleThisEvent, value: Int64(window.windowNumber))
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

    /// The page's frames whose site its own scripts can't reach, outermost first.
    func frames(in pageID: UUID) async -> [any EnginePageFrame] {
        guard let page = pages.page(pageID), let webView = page.webView as WKWebView?,
            webView.responds(to: Self.framesSelector)
        else { return [] }
        /// WebKit answers on the main thread, where the tree stays.
        struct Tree: @unchecked Sendable { let root: NSObject? }
        let root = await withCheckedContinuation { (continuation: CheckedContinuation<Tree, Never>) in
            let answer: @convention(block) (NSObject?) -> Void = { continuation.resume(returning: Tree(root: $0)) }
            // `perform` would take the nothing this returns for an object, and keep the view alive.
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
                if origin != Self.origin(of: parent) {
                    found.append(frame)
                }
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
    private static let framesSelector = NSSelectorFromString("_frames:")

    private static func origin(of frame: WKFrameInfo) -> String {
        let origin = frame.securityOrigin
        guard !origin.host.isEmpty else { return "" }
        return "\(origin.protocol)://\(origin.host)" + (origin.port == 0 ? "" : ":\(origin.port)")
    }

    // MARK: - Actions - Input

    func click(_ request: ClickPage) -> Bool {
        guard let page = pages.page(request.pageID) else { return false }
        stages[request.pageID]?.ensureStaged()
        guard page.webView.window != nil else {
            return synthesize(
                request.pageID, request.inputID,
                [
                    "kind": "click", "x": request.point.x, "y": request.point.y, "button": request.button.rawValue,
                    "count": request.count, "modifiers": request.modifiers.rawValue,
                ])
        }
        beginActing(in: request.pageID)
        Task { @MainActor [weak self] in
            defer { self?.endActing(in: request.pageID) }
            let delivered = await self?.performNativeClick(request) ?? false
            self?.present(
                .pageInputDelivered(
                    PageInputDelivered(
                        pageID: request.pageID, inputID: request.inputID, delivered: delivered, trusted: delivered)))
        }
        return true
    }

    func hover(_ request: HoverPage) -> Bool {
        guard let page = pages.page(request.pageID) else { return false }
        stages[request.pageID]?.ensureStaged()
        guard let window = page.webView.window else {
            return synthesize(
                request.pageID, request.inputID, ["kind": "hover", "x": request.point.x, "y": request.point.y])
        }
        beginActing(in: request.pageID)
        defer { endActing(in: request.pageID) }
        let delivered = dispatchMouseMove(to: request.point, in: page.webView, window: window)
        if delivered { lastPointerPoints[request.pageID] = request.point }
        present(
            .pageInputDelivered(
                PageInputDelivered(
                    pageID: request.pageID, inputID: request.inputID, delivered: delivered, trusted: delivered)))
        return true
    }

    func scroll(_ request: ScrollPage) -> Bool {
        guard let page = pages.page(request.pageID) else { return false }
        stages[request.pageID]?.ensureStaged()
        guard let window = page.webView.window else {
            return synthesize(
                request.pageID, request.inputID,
                [
                    "kind": "scroll", "x": request.point.x, "y": request.point.y, "dx": request.deltaX,
                    "dy": request.deltaY,
                ])
        }
        beginActing(in: request.pageID)
        defer { endActing(in: request.pageID) }
        let viewPoint = Self.viewPoint(fromCSS: request.point, in: page.webView)
        let windowPoint = page.webView.convert(viewPoint, to: nil)
        let delivered: Bool
        if let event = Self.scrollEvent(
            wheelDeltaX: -request.deltaX, wheelDeltaY: -request.deltaY, at: windowPoint, in: window)
        {
            page.webView.scrollWheel(with: event)
            delivered = true
        } else {
            delivered = false
        }
        present(
            .pageInputDelivered(
                PageInputDelivered(
                    pageID: request.pageID, inputID: request.inputID, delivered: delivered, trusted: delivered)))
        return true
    }

    func type(_ request: TypeInPage) -> Bool {
        guard let page = pages.page(request.pageID) else { return false }
        stages[request.pageID]?.ensureStaged()
        guard page.webView.window != nil else {
            return synthesize(request.pageID, request.inputID, ["kind": "type", "text": request.text])
        }
        beginActing(in: request.pageID)
        Task { @MainActor [weak self] in
            defer { self?.endActing(in: request.pageID) }
            let delivered = await self?.performNativeType(request) ?? false
            self?.present(
                .pageInputDelivered(
                    PageInputDelivered(
                        pageID: request.pageID, inputID: request.inputID, delivered: delivered, trusted: delivered)))
        }
        return true
    }

    func press(_ request: PressKeyInPage) -> Bool {
        guard let page = pages.page(request.pageID) else { return false }
        stages[request.pageID]?.ensureStaged()
        guard page.webView.window != nil else {
            return synthesize(
                request.pageID, request.inputID,
                [
                    "kind": "key", "key": request.key.key, "code": request.key.code, "keyCode": request.key.keyCode,
                    "text": request.key.text ?? "", "modifiers": request.modifiers.rawValue,
                ])
        }
        beginActing(in: request.pageID)
        Task { @MainActor [weak self] in
            defer { self?.endActing(in: request.pageID) }
            let delivered = await self?.performNativePress(request) ?? false
            self?.present(
                .pageInputDelivered(
                    PageInputDelivered(
                        pageID: request.pageID, inputID: request.inputID, delivered: delivered, trusted: delivered)))
        }
        return true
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
        for step in 1...Self.clickApproachSteps {
            guard let window = webView.window else { return false }
            let fraction = Double(step) / Double(Self.clickApproachSteps)
            let point = PagePoint(
                x: start.x + (request.point.x - start.x) * fraction,
                y: start.y + (request.point.y - start.y) * fraction)
            _ = dispatchMouseMove(to: point, in: webView, window: window)
            if step < Self.clickApproachSteps {
                try? await Task.sleep(for: Self.clickApproachStepDelay)
            }
        }
        lastPointerPoints[request.pageID] = request.point
        guard let window = webView.window ?? (initialWindow.isVisible ? initialWindow : nil) else { return false }
        if window.firstResponder !== webView {
            window.makeFirstResponder(webView)
        }
        let viewPoint = Self.viewPoint(fromCSS: request.point, in: webView)
        let windowPoint = webView.convert(viewPoint, to: nil)
        let modifiers = Self.nsModifiers(from: request.modifiers)
        let downType: NSEvent.EventType
        let upType: NSEvent.EventType
        switch request.button {
        case .primary:
            downType = .leftMouseDown
            upType = .leftMouseUp
        case .secondary:
            downType = .rightMouseDown
            upType = .rightMouseUp
        case .middle:
            downType = .otherMouseDown
            upType = .otherMouseUp
        }
        let count = max(1, request.count)
        for click in 1...count {
            guard let activeWindow = webView.window else { return false }
            guard
                let down = Self.mouseEvent(
                    type: downType, location: windowPoint, in: activeWindow, modifierFlags: modifiers,
                    clickCount: click, pressure: 1)
            else { return false }
            Self.deliverMouse(down, to: webView, button: request.button)
            try? await Task.sleep(for: Self.clickHoldDelay)
            guard let upWindow = webView.window else { return false }
            guard
                let up = Self.mouseEvent(
                    type: upType, location: windowPoint, in: upWindow, modifierFlags: modifiers,
                    clickCount: click, pressure: 0)
            else { return false }
            Self.deliverMouse(up, to: webView, button: request.button)
            if click < count {
                try? await Task.sleep(for: Self.multiClickGapDelay)
            }
        }
        return true
    }

    private func performNativeType(_ request: TypeInPage) async -> Bool {
        guard let page = pages.page(request.pageID), let window = page.webView.window else { return false }
        let webView = page.webView
        if request.text.isEmpty { return true }
        let isShortASCII =
            request.text.count <= Self.maxPerKeystrokeTypeLength
            && request.text.allSatisfy { character in
                character.isASCII && ((character >= " " && character <= "~") || "\n\r\t".contains(character))
            }
        if isShortASCII {
            for (index, character) in request.text.enumerated() {
                guard let activeWindow = webView.window,
                    let key = Self.virtualKey(forCharacter: character)
                else { return false }
                let delivered = await dispatchVirtualKey(
                    key, modifiers: key.extraModifiers, in: webView, window: activeWindow)
                guard delivered else { return false }
                if index + 1 < request.text.count {
                    try? await Task.sleep(for: Self.typeKeystrokeGapDelay)
                }
            }
            return true
        }
        guard let inputClient = webView as? NSTextInputClient else { return false }
        _ = window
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
        guard
            let down = Self.keyEvent(
                type: .keyDown, in: window, keyCode: key.keyCode, characters: key.characters,
                charactersIgnoringModifiers: key.charactersIgnoringModifiers, modifierFlags: modifiers)
        else { return false }
        if !modifiers.contains(.command) || !webView.performKeyEquivalent(with: down) {
            webView.keyDown(with: down)
        }
        try? await Task.sleep(for: Self.keyHoldDelay)
        guard let upWindow = webView.window else { return false }
        if let up = Self.keyEvent(
            type: .keyUp, in: upWindow, keyCode: key.keyCode, characters: key.characters,
            charactersIgnoringModifiers: key.charactersIgnoringModifiers, modifierFlags: modifiers)
        {
            webView.keyUp(with: up)
        }
        return true
    }

    private func dispatchMouseMove(to point: PagePoint, in webView: WKWebView, window: NSWindow) -> Bool {
        let viewPoint = Self.viewPoint(fromCSS: point, in: webView)
        let windowPoint = webView.convert(viewPoint, to: nil)
        guard let event = Self.mouseEvent(type: .mouseMoved, location: windowPoint, in: window) else { return false }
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
        switch key.key {
        case "Enter": return VirtualKey(kVK_Return, "\r")
        case "Tab": return VirtualKey(kVK_Tab, "\t")
        case "Escape": return VirtualKey(kVK_Escape, "\u{1b}")
        case "Backspace": return VirtualKey(kVK_Delete, "\u{7f}")
        case "Delete":
            return VirtualKey(kVK_ForwardDelete, String(UnicodeScalar(NSDeleteFunctionKey)!), modifiers: .function)
        case " ":
            return VirtualKey(kVK_Space, " ")
        case "ArrowUp":
            return VirtualKey(
                kVK_UpArrow, String(UnicodeScalar(NSUpArrowFunctionKey)!), modifiers: [.numericPad, .function])
        case "ArrowDown":
            return VirtualKey(
                kVK_DownArrow, String(UnicodeScalar(NSDownArrowFunctionKey)!), modifiers: [.numericPad, .function])
        case "ArrowLeft":
            return VirtualKey(
                kVK_LeftArrow, String(UnicodeScalar(NSLeftArrowFunctionKey)!), modifiers: [.numericPad, .function])
        case "ArrowRight":
            return VirtualKey(
                kVK_RightArrow, String(UnicodeScalar(NSRightArrowFunctionKey)!), modifiers: [.numericPad, .function])
        case "Home":
            return VirtualKey(kVK_Home, String(UnicodeScalar(NSHomeFunctionKey)!), modifiers: .function)
        case "End":
            return VirtualKey(kVK_End, String(UnicodeScalar(NSEndFunctionKey)!), modifiers: .function)
        case "PageUp":
            return VirtualKey(kVK_PageUp, String(UnicodeScalar(NSPageUpFunctionKey)!), modifiers: .function)
        case "PageDown":
            return VirtualKey(kVK_PageDown, String(UnicodeScalar(NSPageDownFunctionKey)!), modifiers: .function)
        case "F1": return VirtualKey(kVK_F1, String(UnicodeScalar(NSF1FunctionKey)!), modifiers: .function)
        case "F2": return VirtualKey(kVK_F2, String(UnicodeScalar(NSF2FunctionKey)!), modifiers: .function)
        case "F3": return VirtualKey(kVK_F3, String(UnicodeScalar(NSF3FunctionKey)!), modifiers: .function)
        case "F4": return VirtualKey(kVK_F4, String(UnicodeScalar(NSF4FunctionKey)!), modifiers: .function)
        case "F5": return VirtualKey(kVK_F5, String(UnicodeScalar(NSF5FunctionKey)!), modifiers: .function)
        case "F6": return VirtualKey(kVK_F6, String(UnicodeScalar(NSF6FunctionKey)!), modifiers: .function)
        case "F7": return VirtualKey(kVK_F7, String(UnicodeScalar(NSF7FunctionKey)!), modifiers: .function)
        case "F8": return VirtualKey(kVK_F8, String(UnicodeScalar(NSF8FunctionKey)!), modifiers: .function)
        case "F9": return VirtualKey(kVK_F9, String(UnicodeScalar(NSF9FunctionKey)!), modifiers: .function)
        case "F10": return VirtualKey(kVK_F10, String(UnicodeScalar(NSF10FunctionKey)!), modifiers: .function)
        case "F11": return VirtualKey(kVK_F11, String(UnicodeScalar(NSF11FunctionKey)!), modifiers: .function)
        case "F12": return VirtualKey(kVK_F12, String(UnicodeScalar(NSF12FunctionKey)!), modifiers: .function)
        default:
            guard key.key.count == 1, let character = key.key.first else { return nil }
            return virtualKey(forCharacter: character)
        }
    }

    private static func virtualKey(forCharacter character: Character) -> VirtualKey? {
        switch character {
        case "\r", "\n": return VirtualKey(kVK_Return, "\r")
        case "\t": return VirtualKey(kVK_Tab, "\t")
        case " ": return VirtualKey(kVK_Space, " ")
        case "a", "A":
            return VirtualKey(kVK_ANSI_A, String(character), "a", modifiers: character.isUppercase ? .shift : [])
        case "b", "B":
            return VirtualKey(kVK_ANSI_B, String(character), "b", modifiers: character.isUppercase ? .shift : [])
        case "c", "C":
            return VirtualKey(kVK_ANSI_C, String(character), "c", modifiers: character.isUppercase ? .shift : [])
        case "d", "D":
            return VirtualKey(kVK_ANSI_D, String(character), "d", modifiers: character.isUppercase ? .shift : [])
        case "e", "E":
            return VirtualKey(kVK_ANSI_E, String(character), "e", modifiers: character.isUppercase ? .shift : [])
        case "f", "F":
            return VirtualKey(kVK_ANSI_F, String(character), "f", modifiers: character.isUppercase ? .shift : [])
        case "g", "G":
            return VirtualKey(kVK_ANSI_G, String(character), "g", modifiers: character.isUppercase ? .shift : [])
        case "h", "H":
            return VirtualKey(kVK_ANSI_H, String(character), "h", modifiers: character.isUppercase ? .shift : [])
        case "i", "I":
            return VirtualKey(kVK_ANSI_I, String(character), "i", modifiers: character.isUppercase ? .shift : [])
        case "j", "J":
            return VirtualKey(kVK_ANSI_J, String(character), "j", modifiers: character.isUppercase ? .shift : [])
        case "k", "K":
            return VirtualKey(kVK_ANSI_K, String(character), "k", modifiers: character.isUppercase ? .shift : [])
        case "l", "L":
            return VirtualKey(kVK_ANSI_L, String(character), "l", modifiers: character.isUppercase ? .shift : [])
        case "m", "M":
            return VirtualKey(kVK_ANSI_M, String(character), "m", modifiers: character.isUppercase ? .shift : [])
        case "n", "N":
            return VirtualKey(kVK_ANSI_N, String(character), "n", modifiers: character.isUppercase ? .shift : [])
        case "o", "O":
            return VirtualKey(kVK_ANSI_O, String(character), "o", modifiers: character.isUppercase ? .shift : [])
        case "p", "P":
            return VirtualKey(kVK_ANSI_P, String(character), "p", modifiers: character.isUppercase ? .shift : [])
        case "q", "Q":
            return VirtualKey(kVK_ANSI_Q, String(character), "q", modifiers: character.isUppercase ? .shift : [])
        case "r", "R":
            return VirtualKey(kVK_ANSI_R, String(character), "r", modifiers: character.isUppercase ? .shift : [])
        case "s", "S":
            return VirtualKey(kVK_ANSI_S, String(character), "s", modifiers: character.isUppercase ? .shift : [])
        case "t", "T":
            return VirtualKey(kVK_ANSI_T, String(character), "t", modifiers: character.isUppercase ? .shift : [])
        case "u", "U":
            return VirtualKey(kVK_ANSI_U, String(character), "u", modifiers: character.isUppercase ? .shift : [])
        case "v", "V":
            return VirtualKey(kVK_ANSI_V, String(character), "v", modifiers: character.isUppercase ? .shift : [])
        case "w", "W":
            return VirtualKey(kVK_ANSI_W, String(character), "w", modifiers: character.isUppercase ? .shift : [])
        case "x", "X":
            return VirtualKey(kVK_ANSI_X, String(character), "x", modifiers: character.isUppercase ? .shift : [])
        case "y", "Y":
            return VirtualKey(kVK_ANSI_Y, String(character), "y", modifiers: character.isUppercase ? .shift : [])
        case "z", "Z":
            return VirtualKey(kVK_ANSI_Z, String(character), "z", modifiers: character.isUppercase ? .shift : [])
        case "0": return VirtualKey(kVK_ANSI_0, "0")
        case ")": return VirtualKey(kVK_ANSI_0, ")", "0", modifiers: .shift)
        case "1": return VirtualKey(kVK_ANSI_1, "1")
        case "!": return VirtualKey(kVK_ANSI_1, "!", "1", modifiers: .shift)
        case "2": return VirtualKey(kVK_ANSI_2, "2")
        case "@": return VirtualKey(kVK_ANSI_2, "@", "2", modifiers: .shift)
        case "3": return VirtualKey(kVK_ANSI_3, "3")
        case "#": return VirtualKey(kVK_ANSI_3, "#", "3", modifiers: .shift)
        case "4": return VirtualKey(kVK_ANSI_4, "4")
        case "$": return VirtualKey(kVK_ANSI_4, "$", "4", modifiers: .shift)
        case "5": return VirtualKey(kVK_ANSI_5, "5")
        case "%": return VirtualKey(kVK_ANSI_5, "%", "5", modifiers: .shift)
        case "6": return VirtualKey(kVK_ANSI_6, "6")
        case "^": return VirtualKey(kVK_ANSI_6, "^", "6", modifiers: .shift)
        case "7": return VirtualKey(kVK_ANSI_7, "7")
        case "&": return VirtualKey(kVK_ANSI_7, "&", "7", modifiers: .shift)
        case "8": return VirtualKey(kVK_ANSI_8, "8")
        case "*": return VirtualKey(kVK_ANSI_8, "*", "8", modifiers: .shift)
        case "9": return VirtualKey(kVK_ANSI_9, "9")
        case "(": return VirtualKey(kVK_ANSI_9, "(", "9", modifiers: .shift)
        case "-": return VirtualKey(kVK_ANSI_Minus, "-")
        case "_": return VirtualKey(kVK_ANSI_Minus, "_", "-", modifiers: .shift)
        case "=": return VirtualKey(kVK_ANSI_Equal, "=")
        case "+": return VirtualKey(kVK_ANSI_Equal, "+", "=", modifiers: .shift)
        case "[": return VirtualKey(kVK_ANSI_LeftBracket, "[")
        case "{": return VirtualKey(kVK_ANSI_LeftBracket, "{", "[", modifiers: .shift)
        case "]": return VirtualKey(kVK_ANSI_RightBracket, "]")
        case "}": return VirtualKey(kVK_ANSI_RightBracket, "}", "]", modifiers: .shift)
        case "\\": return VirtualKey(kVK_ANSI_Backslash, "\\")
        case "|": return VirtualKey(kVK_ANSI_Backslash, "|", "\\", modifiers: .shift)
        case ";": return VirtualKey(kVK_ANSI_Semicolon, ";")
        case ":": return VirtualKey(kVK_ANSI_Semicolon, ":", ";", modifiers: .shift)
        case "'": return VirtualKey(kVK_ANSI_Quote, "'")
        case "\"": return VirtualKey(kVK_ANSI_Quote, "\"", "'", modifiers: .shift)
        case ",": return VirtualKey(kVK_ANSI_Comma, ",")
        case "<": return VirtualKey(kVK_ANSI_Comma, "<", ",", modifiers: .shift)
        case ".": return VirtualKey(kVK_ANSI_Period, ".")
        case ">": return VirtualKey(kVK_ANSI_Period, ">", ".", modifiers: .shift)
        case "/": return VirtualKey(kVK_ANSI_Slash, "/")
        case "?": return VirtualKey(kVK_ANSI_Slash, "?", "/", modifiers: .shift)
        case "`": return VirtualKey(kVK_ANSI_Grave, "`")
        case "~": return VirtualKey(kVK_ANSI_Grave, "~", "`", modifiers: .shift)
        default: return nil
        }
    }

    // MARK: - Actions - Activity

    func observe(_ request: ObservePageActivity) -> Bool {
        guard let page = pages.page(request.pageID) else { return false }
        guard request.observing else {
            stopObserving(page)
            return true
        }
        // A popup shares its opener's controller, whose handlers it must
        // leave alone.
        guard page.ownsUserContentController else { return false }
        let controller = page.webView.configuration.userContentController
        if activities[request.pageID] == nil { activities[request.pageID] = Activity() }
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

    // MARK: - Actions - Rendering

    /// Keeps the page live for the agent as though a window showed it, on a
    /// stage of its own at the size the agent asks for, until the agent lets
    /// it go; see `WebKitAgentStage`.
    func hold(_ request: HoldPageRendering) -> Bool {
        guard request.held else {
            stages.removeValue(forKey: request.pageID)?.end()
            return pages.page(request.pageID) != nil
        }
        guard let page = pages.page(request.pageID), request.width >= 1, request.height >= 1 else { return false }
        if stages[request.pageID] == nil {
            stages[request.pageID] = WebKitAgentStage(
                for: page.webView, size: CGSize(width: request.width, height: request.height))
        }
        return true
    }

    /// Keeps nothing more of `page`, which is closing. A stage still there would take the view back as it leaves its
    /// window, and keep both for as long as Ohm runs.
    func leave(_ page: WebKitEnginePage) {
        stages.removeValue(forKey: page.id)?.end()
        stopObserving(page)
        lastPointerPoints.removeValue(forKey: page.id)
    }

    // MARK: - Actions - Acting

    /// Whether an agent, not the person, is what the page `pageID` answers to
    /// now, so what it opens never comes to the front.
    func isActing(in pageID: UUID) -> Bool { acting[pageID] != nil }

    private func beginActing(in pageID: UUID) { acting[pageID, default: 0] += 1 }

    /// A page may open another a moment after the press that asked for it.
    private func endActing(in pageID: UUID) {
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard let self, let count = acting[pageID] else { return }
            acting[pageID] = count > 1 ? count - 1 : nil
        }
    }

    // MARK: - Mutators

    private func stopObserving(_ page: WebKitEnginePage) {
        activities[page.id] = nil
        let handler = handlers.removeValue(forKey: page.id)
        handler?.stop()
        let script = observerScripts.removeValue(forKey: page.id)
        guard page.ownsUserContentController else { return }
        let controller = page.webView.configuration.userContentController
        if handler != nil {
            controller.removeScriptMessageHandler(forName: Self.handlerName, contentWorld: Self.agentWorld)
        }
        if let script {
            Self.removeUserScript(script, from: controller)
        }
    }

    private static func removeUserScript(_ script: WKUserScript, from controller: WKUserContentController) {
        if controller.responds(to: removeUserScriptSelector) {
            controller.perform(removeUserScriptSelector, with: script)
            return
        }
        let others = controller.userScripts.filter { $0 !== script }
        controller.removeAllUserScripts()
        let kept = controller.userScripts
        others.filter { candidate in !kept.contains { $0 === candidate } }.forEach(controller.addUserScript)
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
            self?.present(
                .pageInputDelivered(
                    PageInputDelivered(pageID: pageID, inputID: inputID, delivered: delivered, trusted: false)))
        }
        return true
    }

    private func keep(_ message: WebKitAgentActivityMessage, for pageID: UUID) {
        guard var activity = activities[pageID] else { return }
        message.kind.keep(message, in: &activity)
        activities[pageID] = activity
    }

    // MARK: - Actions - Values

    /// A script's value as JSON, or JSON null for one with no JSON form.
    private static func json(_ value: Any?) -> String {
        guard let value, !(value is NSNull),
            let data = try? JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed])
        else { return "null" }
        return String(decoding: data, as: UTF8.self)
    }

    /// What a script threw, as its message says.
    private static func message(of error: any Error) -> String {
        let info = (error as NSError).userInfo
        let message = info["WKJavaScriptExceptionMessage"] as? String ?? error.localizedDescription
        return String(message.prefix(maximumText))
    }

    // MARK: - Static Variables - Scripts

    /// Delivers one piece of input as the DOM events the person's own would
    /// cause, at a point in the viewport or to the focused element.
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

    /// Reports uncaught errors, unhandled rejections and resource timings to
    /// the agent watching the page. Runs strictly in the isolated agent world
    /// without patching `.page` `console.*` or exposing globals to page scripts.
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

/// A frame of another site in a WebKit page.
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
