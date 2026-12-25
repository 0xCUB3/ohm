import WebKit
import XCTest

@testable import Ohm

/// A page an agent works in behaves as a shown one while no window shows it, and takes nothing from the person's own.
@MainActor
final class WebKitAgentStageTests: XCTestCase {
    private static let page = """
        <input id=a><input id=b><script>
        window.log = [];
        for (const field of [a, b]) for (const type of ["focus", "blur"])
          field.addEventListener(type, () => log.push(type + field.id));
        window.frames_ = 0;
        (function tick() { frames_++; requestAnimationFrame(tick); })();
        </script>
        """
    private static let probe = """
        a.focus(); b.focus();
        const before = frames_;
        await new Promise((done) => setTimeout(done, 400));
        return [document.visibilityState, document.hasFocus(), frames_ > before, log.join(" "), innerWidth];
        """

    func testAnUnshownPageIsLiveOnlyWhileAnAgentHoldsItAndTakesNoFocus() async throws {
        let person = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 200, height: 100), styleMask: .titled, backing: .buffered,
            defer: false)
        person.isReleasedWhenClosed = false
        let field = NSTextField(frame: CGRect(x: 0, y: 0, width: 100, height: 22))
        person.contentView?.addSubview(field)
        person.makeFirstResponder(field)
        let responder = person.firstResponder
        let keyWindow = NSApp.keyWindow
        defer { person.close() }

        let webView = BrowserDesktopWebView(frame: .zero, configuration: WKWebViewConfiguration())
        let stage = WebKitAgentStage(for: webView, size: CGSize(width: 900, height: 700))
        let loaded = NavigationWait()
        webView.navigationDelegate = loaded
        webView.loadHTMLString(Self.page, baseURL: URL(string: "https://stage.example/"))
        await loaded.value()

        let live = try await answer(webView)
        XCTAssertEqual(live[0] as? String, "visible")
        XCTAssertEqual(live[1] as? Bool, true)
        XCTAssertEqual(live[2] as? Bool, true, "Animation frames run")
        XCTAssertEqual(live[3] as? String, "focusa blura focusb")
        XCTAssertEqual(live[4] as? Int, 900)
        XCTAssertTrue(NSApp.keyWindow === keyWindow)
        XCTAssertTrue(person.firstResponder === responder)
        XCTAssertFalse(webView.window?.canBecomeKey ?? true)
        XCTAssertEqual(webView.window?.alphaValue, 0)

        // A window of the person's takes the view, and the stage takes it back once that window lets it go.
        person.contentView?.addSubview(webView)
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertTrue(webView.window === person)
        webView.removeFromSuperview()
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertNotNil(webView.window)

        stage.end()
        XCTAssertNil(webView.window)
        // WebKit tells its page process a moment later.
        var resting: String?
        for _ in 0..<40 where resting != "hidden" {
            try await Task.sleep(for: .milliseconds(50))
            resting =
                try await webView.callAsyncJavaScript("return document.visibilityState", contentWorld: .page) as? String
        }
        XCTAssertEqual(resting, "hidden")
    }

    func testStageWindowMatchesActiveGeometryAndReportsOuterChrome() async throws {
        let reference = NSWindow(
            contentRect: CGRect(x: 120, y: 140, width: 800, height: 600), styleMask: .titled, backing: .buffered,
            defer: false)
        reference.isReleasedWhenClosed = false
        defer { reference.close() }

        let webView = BrowserDesktopWebView(frame: .zero, configuration: WKWebViewConfiguration())
        let stage = WebKitAgentStage(for: webView, size: CGSize(width: 900, height: 700))
        defer { stage.end() }

        let stageWindow = try XCTUnwrap(webView.window)
        let screen = try XCTUnwrap(stageWindow.screen)
        XCTAssertEqual(stageWindow.backingScaleFactor, screen.backingScaleFactor)
        XCTAssertGreaterThan(stageWindow.frame.height, 700)
        XCTAssertNotEqual(stageWindow.frame.origin, .zero)
        XCTAssertEqual(webView.frame.origin, .zero)
        XCTAssertEqual(webView.frame.size, CGSize(width: 900, height: 700))
    }

    func testNativeInputDeliversTrustedEventsAndObserverStaysOutOfPageWorld() async throws {
        let html = """
            <!doctype html>
            <html>
            <body style="margin:0; height:2400px;">
              <button id="btn" style="position:absolute; left:20px; top:20px; width:120px; height:40px;">Go</button>
              <input id="field" type="text" style="position:absolute; left:20px; top:80px; width:200px; height:30px;">
              <script>
                window.events = [];
                window.origConsoleLog = console.log;
                const btn = document.getElementById('btn');
                const field = document.getElementById('field');
                for (const type of ['mousemove', 'mousedown', 'mouseup', 'click']) {
                  btn.addEventListener(type, (e) => window.events.push([type, e.isTrusted]));
                }
                window.addEventListener('wheel', (e) => window.events.push(['wheel', e.isTrusted]), { passive: true });
                for (const type of ['keydown', 'input', 'keyup']) {
                  field.addEventListener(type, (e) => window.events.push([type, e.isTrusted]));
                }
              </script>
            </body>
            </html>
            """

        let webView = BrowserDesktopWebView(frame: .zero, configuration: WKWebViewConfiguration())
        let stage = WebKitAgentStage(for: webView, size: CGSize(width: 800, height: 600))
        defer { stage.end() }

        let loaded = NavigationWait()
        webView.navigationDelegate = loaded
        webView.loadHTMLString(html, baseURL: URL(string: "https://native-input.example/"))
        await loaded.value()

        let window = try XCTUnwrap(webView.window)
        // Hover
        let hoverPoint = WebKitPageAgents.viewPoint(fromCSS: PagePoint(x: 60, y: 40), in: webView)
        let hoverWindowPoint = webView.convert(hoverPoint, to: nil)
        let hoverEvent = try XCTUnwrap(
            WebKitPageAgents.mouseEvent(type: .mouseMoved, location: hoverWindowPoint, in: window))
        webView.mouseMoved(with: hoverEvent)

        // Click
        let down = try XCTUnwrap(
            WebKitPageAgents.mouseEvent(
                type: .leftMouseDown, location: hoverWindowPoint, in: window, clickCount: 1, pressure: 1))
        let up = try XCTUnwrap(
            WebKitPageAgents.mouseEvent(
                type: .leftMouseUp, location: hoverWindowPoint, in: window, clickCount: 1, pressure: 0))
        webView.mouseDown(with: down)
        webView.mouseUp(with: up)

        // Focus field and type trusted keystrokes (allow WebContent IPC for click focus first).
        let fieldPoint = WebKitPageAgents.viewPoint(fromCSS: PagePoint(x: 80, y: 95), in: webView)
        let fieldWindowPoint = webView.convert(fieldPoint, to: nil)
        webView.mouseDown(
            with: try XCTUnwrap(
                WebKitPageAgents.mouseEvent(
                    type: .leftMouseDown, location: fieldWindowPoint, in: window, clickCount: 1, pressure: 1)))
        webView.mouseUp(
            with: try XCTUnwrap(
                WebKitPageAgents.mouseEvent(
                    type: .leftMouseUp, location: fieldWindowPoint, in: window, clickCount: 1, pressure: 0)))
        try await Task.sleep(for: .milliseconds(80))
        let keyDown = try XCTUnwrap(
            WebKitPageAgents.keyEvent(type: .keyDown, in: window, keyCode: 0, characters: "a"))
        let keyUp = try XCTUnwrap(WebKitPageAgents.keyEvent(type: .keyUp, in: window, keyCode: 0, characters: "a"))
        webView.keyDown(with: keyDown)
        webView.keyUp(with: keyUp)

        // Scroll after clicking the top-of-page field so the field stays in view during its click.
        let scroll = try XCTUnwrap(
            WebKitPageAgents.scrollEvent(wheelDeltaX: 0, wheelDeltaY: -120, at: hoverWindowPoint, in: window))
        XCTAssertTrue(scroll.phase.isEmpty)
        XCTAssertTrue(scroll.momentumPhase.isEmpty)
        XCTAssertEqual(scroll.locationInWindow.x, hoverWindowPoint.x, accuracy: 0.5)
        XCTAssertEqual(scroll.locationInWindow.y, hoverWindowPoint.y, accuracy: 0.5)
        webView.scrollWheel(with: scroll)

        try await Task.sleep(for: .milliseconds(100))
        let rawEvents =
            try await webView.callAsyncJavaScript("return window.events;", contentWorld: .page) as? [[Any]] ?? []
        let activeID =
            try await webView.callAsyncJavaScript("return document.activeElement?.id;", contentWorld: .page) as? String
        let fieldValue =
            try await webView.callAsyncJavaScript(
                "return document.getElementById('field').value;", contentWorld: .page) as? String
        let scrollY =
            try await webView.callAsyncJavaScript("return window.scrollY;", contentWorld: .page) as? Double ?? 0
        let summary = "active=\(activeID ?? "nil") value=\(fieldValue ?? "nil") scrollY=\(scrollY) events=\(rawEvents)"
        XCTAssertFalse(rawEvents.isEmpty, summary)
        XCTAssertTrue(rawEvents.contains { ($0[0] as? String) == "click" && ($0[1] as? Bool) == true }, summary)
        XCTAssertTrue(rawEvents.contains { ($0[0] as? String) == "wheel" && ($0[1] as? Bool) == true }, summary)
        XCTAssertTrue(rawEvents.contains { ($0[0] as? String) == "keydown" && ($0[1] as? Bool) == true }, summary)
        XCTAssertTrue(rawEvents.contains { ($0[0] as? String) == "input" && ($0[1] as? Bool) == true }, summary)
        XCTAssertGreaterThan(scrollY, 0, summary)
        XCTAssertEqual(fieldValue, "a", summary)

        // atomicEvaluateBody defaults to no `.page`-world `window.__ohmCustomScriptRan` stamp.
        let evalBody = OhmOhmBrowserBridge.atomicEvaluateBody(
            expectedOrigin: "https://native-input.example", scriptBody: "return 42;", isExpression: false)
        _ = try await webView.callAsyncJavaScript(evalBody, contentWorld: .page)
        let hasCustomMarker =
            try await webView.callAsyncJavaScript(
                "return ' __ohmCustomScriptRan'.trim() in window;", contentWorld: .page) as? Bool
        XCTAssertEqual(hasCustomMarker, false)
        let hasActivityMarker =
            try await webView.callAsyncJavaScript(
                "return '__ohmAgentActivity' in globalThis || Boolean(window.webkit?.messageHandlers?.ohmAgentActivity);",
                contentWorld: .page) as? Bool
        XCTAssertEqual(hasActivityMarker, false)
        let consoleUnpatched =
            try await webView.callAsyncJavaScript("return console.log === window.origConsoleLog;", contentWorld: .page)
            as? Bool
        XCTAssertEqual(consoleUnpatched, true)
    }

    func testWindowLocalYFlipAndCursorRestoreGuard() {
        let local = OhmMacComputerScreen.windowLocalLocation(for: CGPoint(x: 42, y: 120), windowHeight: 600)
        XCTAssertEqual(local.x, 42)
        XCTAssertEqual(local.y, 480)

        XCTAssertTrue(
            OhmMacComputerScreen.shouldRestoreCursor(
                lastPosted: CGPoint(x: 100, y: 100), current: CGPoint(x: 103, y: 104), userInterrupted: false))
        XCTAssertFalse(
            OhmMacComputerScreen.shouldRestoreCursor(
                lastPosted: CGPoint(x: 100, y: 100), current: CGPoint(x: 130, y: 100), userInterrupted: false))
        XCTAssertFalse(
            OhmMacComputerScreen.shouldRestoreCursor(
                lastPosted: CGPoint(x: 100, y: 100), current: CGPoint(x: 100, y: 100), userInterrupted: true))
    }

    func testResponderRestorationProtectsVisibleSiblingInputAndSkipsHiddenStage() {
        let visible = NSWindow(
            contentRect: CGRect(x: 120, y: 140, width: 500, height: 400), styleMask: .titled, backing: .buffered,
            defer: false)
        visible.isReleasedWhenClosed = false
        defer { visible.close() }
        let webView = BrowserDesktopWebView(frame: CGRect(x: 0, y: 0, width: 300, height: 400))
        let composer = NSTextField(frame: CGRect(x: 310, y: 20, width: 170, height: 24))
        visible.contentView?.addSubview(webView)
        visible.contentView?.addSubview(composer)
        visible.orderFront(nil)
        visible.makeFirstResponder(composer)

        XCTAssertTrue(WebKitPageAgents.shouldRestoreResponder(composer, for: webView, in: visible))
        XCTAssertFalse(WebKitPageAgents.shouldRestoreResponder(webView, for: webView, in: visible))

        let hidden = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 300, height: 200), styleMask: .titled, backing: .buffered,
            defer: false)
        hidden.isReleasedWhenClosed = false
        defer { hidden.close() }
        let hiddenComposer = NSTextField(frame: CGRect(x: 0, y: 0, width: 100, height: 24))
        hidden.contentView?.addSubview(hiddenComposer)
        hidden.makeFirstResponder(hiddenComposer)
        XCTAssertFalse(WebKitPageAgents.shouldRestoreResponder(hiddenComposer, for: webView, in: hidden))
    }

    private func answer(_ webView: WKWebView) async throws -> [Any] {
        let answer = try await webView.callAsyncJavaScript(Self.probe, contentWorld: .page)
        return try XCTUnwrap(answer as? [Any])
    }
}

@MainActor
private final class NavigationWait: NSObject, WKNavigationDelegate {
    private var continuation: CheckedContinuation<Void, Never>?
    private var isDone = false

    func value() async {
        guard !isDone else { return }
        await withCheckedContinuation { continuation = $0 }
    }

    func webView(_: WKWebView, didFinish _: WKNavigation!) {
        isDone = true
        continuation?.resume()
        continuation = nil
    }
}
