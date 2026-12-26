import AppKit
import OhmAgentRuntime
import OhmDeviceLink
import ScreenCaptureKit
import Synchronization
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

    func testTakeoverScrollTargetsThePanelUnderTheViewerWithoutAPointerMove() async throws {
        let app = try BrowserMacApplication()
        let bridge = OhmOhmBrowserBridge(application: app)
        defer { bridge.release() }
        let server = try await OhmHiddenCopyTests.Server(
            html: """
                <!doctype html>
                <style>
                  body { margin: 0; display: flex }
                  section { width: 50vw; height: 100vh; overflow: auto }
                  div { height: 300vh }
                </style>
                <section id="left"><div></div></section><section id="right"><div></div></section>
                """)
        defer { server.listener.cancel() }
        let space = try XCTUnwrap(app.browser.shownSpace)
        let id = try XCTUnwrap(app.browser.openNewTab(url: server.url, in: space.id, selecting: true))
        let page = try bridge.page(id, reading: true)
        await bridge.settle(page)
        // Wait for WebKit to render the scrollable regions before sending the first wheel event.
        _ = try await page.webView.callAsyncJavaScript(
            "await new Promise(requestAnimationFrame); await new Promise(requestAnimationFrame);", contentWorld: .page)
        let input = OhmTakeoverInput()
        let target = OhmTakeoverInput.Target.browserPage(page)
        await input.apply([.init(kind: .scroll, u: 0.75, v: 0.25, deltaY: -120)], to: target)
        func rightOffset(after previous: Double) async throws -> Double {
            let positions =
                try await page.webView.callAsyncJavaScript(
                    """
                    for (let i = 0; i < 60 && right.scrollTop <= previous; i++)
                      await new Promise(requestAnimationFrame);
                    return [left.scrollTop, right.scrollTop];
                    """, arguments: ["previous": previous], contentWorld: .page) as? [Double]
            XCTAssertEqual(positions?.first, 0)
            return try XCTUnwrap(positions?.last)
        }
        let first = try await rightOffset(after: 0)
        XCTAssertGreaterThan(first, 0)

        bridge.releaseRenderingHolds()
        XCTAssertNil(page.nativeView.window)
        await input.apply([.init(kind: .scroll, deltaY: -120)], to: target)
        let second = try await rightOffset(after: first)
        XCTAssertGreaterThan(second, first)
    }

    /// What a viewer does to another Mac's simulator arrives as whole gestures, in order, and only while it may.
    func testSimulatorTakesGesturesInOrderAndNothingOnceTheViewerMayNot() async {
        var acted: [OhmDeviceAction] = []
        let input = OhmTakeoverInput(actOnDevice: { _, action in acted.append(action) })
        let info = OhmDeviceInfo(
            id: "emulator-0", name: "Pixel", platform: .android, state: .booted,
            screenSize: CGSize(width: 1200, height: 2400))
        let target = OhmTakeoverInput.Target.device(OhmTakeoverDevice(info, viewer: "viewer"))
        let applied = await input.apply(
            [
                .init(kind: .pointerDown, u: 0.5, v: 0.5), .init(kind: .pointerUp, u: 0.5, v: 0.5),
                .init(kind: .pointerDown, u: 0.5, v: 0.75), .init(kind: .pointerMove, u: 0.5, v: 0.5),
                .init(kind: .pointerUp, u: 0.5, v: 0.25), .init(kind: .text, text: "hi\nyou"),
                .init(kind: .keyDown, keyCode: 51), .init(kind: .keyDown, keyCode: 115),
                .init(kind: .keyDown, keyCode: 51, modifiers: .command),
            ], to: target)
        XCTAssertTrue(applied)
        XCTAssertEqual(
            acted,
            [
                .tap(xNorm: 0.5, yNorm: 0.5),
                .swipe(durationMs: 80, xNorm: 0.5, yNorm: 0.75, endXNorm: 0.5, endYNorm: 0.25),
                .type(text: "hi"), .key(code: "return"), .type(text: "you"), .key(code: "delete"), .button(.home),
                .button(.back),
            ])

        acted = []
        let secret = await input.apply(
            [.init(kind: .text, text: "hunter2!", secretOrigin: "https://example.com")], to: target)
        XCTAssertFalse(secret)
        // Permission that goes while a long text is typed stops the rest of it.
        let long = String(repeating: "a", count: 400)
        await input.apply([.init(kind: .text, text: long)], to: target) { acted.count < 3 }
        XCTAssertEqual(acted.count, 3)
        input.releaseHeldInputs(on: target)
        let late = await input.apply([.init(kind: .keyDown, keyCode: 115)], to: target)
        XCTAssertFalse(late)
        XCTAssertEqual(acted.count, 3)
    }

    /// A person signing in from afar types into a page no window shows. It goes in at once and in order, and a saved
    /// password only while the page is where it was chosen for.
    func testLiveSignInTypesInOrderWithoutPausesAndKeepsSecretsToTheirSite() async throws {
        let app = try BrowserMacApplication()
        let bridge = OhmOhmBrowserBridge(application: app)
        defer { bridge.release() }
        let server = try await OhmHiddenCopyTests.Server(
            html: """
                <!doctype html>
                <style>body { margin: 0 } input { position: absolute; left: 0; width: 50vw; height: 20vh }</style>
                <input id=name style="top: 0"><input id=pass type=password style="top: 50vh">
                """)
        defer { server.listener.cancel() }
        let space = try XCTUnwrap(app.browser.shownSpace)
        let id = try XCTUnwrap(app.browser.openNewTab(url: server.url, in: space.id, selecting: false))
        let page = try bridge.page(id, reading: true)
        await bridge.settle(page)
        bridge.releaseRenderingHolds()
        XCTAssertNil(page.nativeView.window)
        let input = OhmTakeoverInput()
        let target = OhmTakeoverInput.Target.browserPage(page)
        func click(_ v: Double) async {
            await input.apply(
                [.init(kind: .pointerDown, u: 0.2, v: v), .init(kind: .pointerUp, u: 0.2, v: v)], to: target)
        }
        func value(_ field: String, is expected: String) async throws -> String? {
            var found: String?
            for _ in 0..<60 where found != expected {
                try await Task.sleep(for: .milliseconds(20))
                found =
                    try await page.webView.callAsyncJavaScript(
                        "return document.getElementById(field).value", arguments: ["field": field],
                        contentWorld: .page) as? String
            }
            return found
        }
        await click(0.1)
        for _ in 0..<60 {
            if await input.isTextInputFocused(on: target) { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        let place = await input.focusedField(on: target)
        XCTAssertEqual(try XCTUnwrap(place).v, 0.1, accuracy: 0.05)

        var events: [TakeoverInputEvent] = []
        for letter in "aB3@'zażółć漢🙂mnopqr" {
            events += [
                .init(kind: .text, text: "\(letter)x"), .init(kind: .keyDown, keyCode: 51),
                .init(kind: .keyUp, keyCode: 51),
            ]
        }
        let started = ContinuousClock.now
        await input.apply(events, to: target)
        // As many presses with an agent's pauses take at least 280 ms.
        XCTAssertLessThan(ContinuousClock.now - started, .milliseconds(250))
        let typed = try await value("name", is: "aB3@'zażółć漢🙂mnopqr")
        XCTAssertEqual(typed, "aB3@'zażółć漢🙂mnopqr")

        let origin = try XCTUnwrap(CredentialOrigin(url: server.url)).description
        await click(0.6)
        let password = TakeoverInputEvent(kind: .text, text: "hunter2!", secretOrigin: origin)
        var accepted = false
        for _ in 0..<60 where !accepted { accepted = await input.apply([password], to: target) }
        XCTAssertTrue(accepted)
        let elsewhere = await input.apply(
            [.init(kind: .text, text: "leak", secretOrigin: "https://example.com")], to: target)
        XCTAssertFalse(elsewhere)
        let filled = try await value("pass", is: "hunter2!")
        XCTAssertEqual(filled, "hunter2!")
        _ = try await page.webView.callAsyncJavaScript("document.activeElement.blur()", contentWorld: .page)
        let blind = await input.apply([password], to: target)
        XCTAssertFalse(blind)
    }

    func testCoveredPicturesKeepEveryPixelAndCoverCardsFromThePersonSigningInToo() async throws {
        let app = try BrowserMacApplication()
        let bridge = OhmOhmBrowserBridge(application: app)
        defer { bridge.release() }
        let server = try await OhmHiddenCopyTests.Server(
            html: """
                <!doctype html>
                <style>
                  body { margin: 0; background: rgb(200, 30, 60) }
                  input { position: absolute; left: 0; width: 100vw; height: 40vh; border: 0; background: #0f0 }
                </style>
                <input type=password value=secret style="top: 0">
                <input autocomplete=cc-number value=4242424242424242 style="top: 50vh">
                """)
        defer { server.listener.cancel() }
        let space = try XCTUnwrap(app.browser.shownSpace)
        let id = try XCTUnwrap(app.browser.openNewTab(url: server.url, in: space.id, selecting: false))
        let page = try bridge.page(id)
        await bridge.settle(page)
        _ = try await page.webView.callAsyncJavaScript(
            "await new Promise(requestAnimationFrame); await new Promise(requestAnimationFrame);", contentWorld: .page)
        func colors(_ picture: CoveredPicture) -> [[Int]] {
            let bitmap = NSBitmapImageRep(cgImage: picture.image)
            return [0.35, 0.45, 0.85].map { v in
                var pixel = [0, 0, 0, 0]
                let (x, y) = (bitmap.pixelsWide - 20, Int(Double(bitmap.pixelsHigh) * v))
                bitmap.getPixel(&pixel, atX: x, y: y)
                return pixel
            }
        }
        let uncovered = await withCheckedContinuation { done in
            page.takePicture(area: nil, width: 600) { done.resume(returning: $0) }
        }
        let native = try XCTUnwrap(uncovered?.cgImage(forProposedRect: nil, context: nil, hints: nil))
        let anyone = await page.coveredPicture(width: 600, for: .anyone, fingerprints: true)
        let person = await page.coveredPicture(width: 600, for: .personSigningIn, fingerprints: true)
        let (all, own) = (try XCTUnwrap(anyone), try XCTUnwrap(person))
        for picture in [all, own] {
            XCTAssertEqual([picture.image.width, picture.image.height], [native.width, native.height])
            XCTAssertEqual(picture.image.colorSpace, native.colorSpace)
        }
        let seen = colors(CoveredPicture(image: native, size: all.size, fingerprint: nil))
        XCTAssertEqual(colors(all)[1], seen[1], "What isn't covered keeps its color")
        XCTAssertNotEqual(colors(all)[0], seen[0])
        XCTAssertNotEqual(colors(all)[2], seen[2])
        XCTAssertEqual(colors(own)[0], seen[0])
        XCTAssertNotEqual(colors(own)[2], seen[2])
        XCTAssertNotNil(all.fingerprint)
        XCTAssertEqual(all.fingerprint, own.fingerprint)
        let still = await page.pictureFingerprint(width: 600)
        XCTAssertEqual(still, all.fingerprint)
        _ = try await page.webView.callAsyncJavaScript(
            """
            document.body.style.background = 'blue';
            await new Promise(requestAnimationFrame); await new Promise(requestAnimationFrame);
            """, contentWorld: .page)
        let changed = await page.pictureFingerprint(width: 600)
        XCTAssertNotEqual(changed, all.fingerprint)
    }

    func testDisplayScrollRejectsMalformedPointsAndPreservesTheHeldButton() async {
        var posted = [CGEvent]()
        let input = OhmTakeoverInput(desktop: .init(isTrusted: { true }, post: { event, _ in posted.append(event) }))
        input.permitsDesktopEvent = { _, _ in true }
        let display = CGMainDisplayID()
        let target = OhmTakeoverInput.Target.display(display)
        await input.apply([.init(kind: .pointerDown, u: 0.25, v: 0.5)], to: target)
        await input.apply(
            [
                .init(kind: .scroll, u: 0.75, v: 0.25, deltaY: 10),
                .init(kind: .scroll, u: 0.2, deltaY: 10),
                .init(kind: .scroll, v: 0.4, deltaY: 10),
                .init(kind: .scroll, u: .nan, v: 0.5, deltaY: 10),
                .init(kind: .scroll, u: 0.5, v: 1.1, deltaY: 10),
                .init(kind: .scroll, deltaY: 10),
            ], to: target)
        input.releaseHeldInputs(on: target)
        let bounds = CGDisplayBounds(display)
        let point = CGPoint(x: bounds.width * 0.75, y: bounds.height * 0.25)
        XCTAssertEqual(posted.map(\.type), [.leftMouseDown, .scrollWheel, .scrollWheel, .leftMouseUp])
        XCTAssertEqual(posted.dropFirst().map(\.location), [point, point, point])
    }

    func testSuspendedLiveInputRechecksSessionLockPermissionAndOwnership() async {
        let window = OhmMacComputerWindow(
            id: .max, pid: -1, layer: 0, bounds: CGRect(x: 20, y: 30, width: 200, height: 100),
            title: nil, isOnScreen: true)
        enum Loss: CaseIterable { case replacement, revocation, lock, ownership }
        for loss in Loss.allCases {
            var posted: [CGEventType] = []
            let input = OhmTakeoverInput(
                desktop: .init(windowQuiet: { true }, post: { event, _ in posted.append(event.type) }))
            let target = OhmTakeoverInput.Target.appWindow(window)
            var active = UUID()
            let original = active
            var permitted = true
            var unlocked = true
            var owned = true
            let applied = await input.apply(
                [.init(kind: .keyDown, keyCode: 4), .init(kind: .keyDown, keyCode: 5)], to: target
            ) {
                if !posted.isEmpty {
                    await withCheckedContinuation { continuation in
                        Task { @MainActor in
                            switch loss {
                            case .replacement: active = UUID()
                            case .revocation: permitted = false
                            case .lock: unlocked = false
                            case .ownership: owned = false
                            }
                            continuation.resume()
                        }
                    }
                }
                return OhmTakeoverHost.permitsAccess(
                    sameSession: active == original, permitted: permitted, shareable: unlocked, owned: owned)
            }
            XCTAssertFalse(applied)
            input.releaseHeldInputs(on: target)
            XCTAssertEqual(posted, [.keyDown, .keyUp])
        }
    }

    func testWindowScrollAndHeldReleasesDuringLocalInput() async throws {
        var quiet = true
        var posted: [CGEvent] = []
        let input = OhmTakeoverInput(
            desktop: .init(windowQuiet: { quiet }, post: { event, _ in posted.append(event) }))
        let window = OhmMacComputerWindow(
            id: .max, pid: -1, layer: 0, bounds: CGRect(x: 20, y: 30, width: 200, height: 100),
            title: nil, isOnScreen: true)
        let target = OhmTakeoverInput.Target.appWindow(window)
        await input.apply(
            [
                .init(kind: .pointerDown, u: 0.25, v: 0.5),
                .init(kind: .scroll, deltaY: 10, modifiers: [.shift, .option]),
                .init(kind: .keyDown, keyCode: 4),
            ], to: target)
        let scroll = try XCTUnwrap(posted.first { $0.type == .scrollWheel })
        XCTAssertEqual(scroll.location, CGPoint(x: 70, y: 80))
        XCTAssertTrue(scroll.flags.contains([.maskShift, .maskAlternate]))
        quiet = false
        await input.apply(
            [
                .init(kind: .keyDown, keyCode: 5), .init(kind: .keyUp, keyCode: 5),
                .init(kind: .keyUp, keyCode: 4), .init(kind: .pointerUp),
            ], to: target)
        XCTAssertEqual(posted.map(\.type), [.leftMouseDown, .scrollWheel, .keyDown, .keyUp, .leftMouseUp])
        input.releaseHeldInputs(on: target)
        XCTAssertEqual(posted.count, 5)
    }

    func testProtectedPageWaitsForCreditAndRefreshesAnUnchangedPicture() async throws {
        let app = try BrowserMacApplication()
        let bridge = OhmOhmBrowserBridge(application: app)
        defer { bridge.release() }
        let server = try await OhmHiddenCopyTests.Server(
            html: "<title>Static</title><input type=password value=secret>")
        defer { server.listener.cancel() }
        let space = try XCTUnwrap(app.browser.shownSpace)
        let id = try XCTUnwrap(app.browser.openNewTab(url: server.url, in: space.id, selecting: true))
        let page = try bridge.page(id, reading: true)
        await bridge.settle(page)
        let capture = OhmTakeoverCapture(source: .browserPage(page), maxWidth: 640, prefersH264: true)
        defer { capture.stop() }
        var credit = false
        var checks = 0
        var frames = [OhmTakeoverEncoder.EncodedFrame]()
        capture.start(
            hasCredit: {
                checks += 1
                return credit
            },
            onFrame: { frame, _ in
                frames.append(frame)
                credit = false
                return true
            })
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(checks, 1)
        for count in 1...2 {
            if count == 2 { capture.requestKeyFrame() }
            credit = true
            capture.creditAvailable()
            let deadline = ContinuousClock.now + .seconds(5)
            while frames.count < count && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(10))
            }
            XCTAssertEqual(frames.count, count)
            XCTAssertTrue(try XCTUnwrap(frames.last).isKeyFrame)
        }
        // A page at rest sends nothing more, and what changes on it afterwards still goes out.
        credit = true
        capture.creditAvailable()
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(frames.count, 2)
        _ = try await page.webView.callAsyncJavaScript(
            "document.body.style.background = 'blue'", contentWorld: .page)
        let deadline = ContinuousClock.now + .seconds(5)
        while frames.count < 3 && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(frames.count, 3)
    }

    func testCaptureComparesEveryChannelAndIgnoresRowPadding() throws {
        func image(changing offset: Int?) throws -> CGImage {
            var bytes = Data(repeating: 100, count: 1024 * 32)
            if let offset { bytes[offset] = 99 }
            return try XCTUnwrap(
                CGImage(
                    width: 251, height: 32, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: 1024,
                    space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: .init(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                    provider: try XCTUnwrap(CGDataProvider(data: bytes as CFData)), decode: nil,
                    shouldInterpolate: false, intent: .defaultIntent))
        }
        let reference = try image(changing: nil)
        XCTAssertTrue(OhmTakeoverCapture.identical(reference, try image(changing: 1023)))
        for channel in 0..<4 {
            XCTAssertFalse(OhmTakeoverCapture.identical(reference, try image(changing: 31 * 1024 + 1000 + channel)))
        }
    }

    func testForegroundReturnCoalescesAndYieldsToUserActivity() throws {
        var focus = OhmComputerFocus()
        let app = NSRunningApplication.current
        let first = focus.schedule(.init(previous: app, target: app, began: .now, windows: 1))
        let borrowed = try XCTUnwrap(focus.take(for: app))
        let second = focus.schedule(borrowed)
        XCTAssertNil(focus.take(for: app, id: first))
        XCTAssertEqual(focus.take(for: app, id: second)?.began, borrowed.began)
        XCTAssertNil(focus.take(for: app, id: second))
        XCTAssertTrue(OhmComputerFocus.mayReturn(sameTarget: true, quiet: true, opened: false))
        XCTAssertFalse(OhmComputerFocus.mayReturn(sameTarget: false, quiet: true, opened: false))
        XCTAssertFalse(OhmComputerFocus.mayReturn(sameTarget: true, quiet: false, opened: false))
        XCTAssertFalse(OhmComputerFocus.mayReturn(sameTarget: true, quiet: true, opened: true))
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

    func testPickWindowRequiresUniqueGeometryAndMatchingTitle() {
        struct StubWindow: Equatable {
            let id: Int
            let frame: CGRect
            let title: String?
        }
        let rect = CGRect(x: 10, y: 20, width: 400, height: 300)
        let first = StubWindow(id: 1, frame: rect, title: "Secrets")
        let second = StubWindow(id: 2, frame: rect, title: "Notes")

        XCTAssertNil(
            OhmMacComputerScreen.pickWindow(
                [first, second], frame: \.frame, title: \.title, matching: rect, title: "Secrets"))
        XCTAssertNil(
            OhmMacComputerScreen.pickWindow(
                [first], frame: \.frame, title: \.title, matching: rect, title: "Notes"))
        let untitled = StubWindow(id: 3, frame: rect, title: nil)
        XCTAssertNil(
            OhmMacComputerScreen.pickWindow(
                [untitled], frame: \.frame, title: \.title, matching: rect, title: "Secrets"))
        XCTAssertEqual(
            OhmMacComputerScreen.pickWindow(
                [first], frame: \.frame, title: \.title, matching: rect, title: "Secrets"),
            first)
        XCTAssertNil(
            OhmMacComputerScreen.pickWindow(
                [first], frame: \.frame, title: \.title, matching: rect, title: nil))
        XCTAssertEqual(
            OhmMacComputerScreen.pickWindow(
                [untitled], frame: \.frame, title: \.title, matching: rect, title: nil),
            untitled)
    }

    func testDecodeChildrenDistinguishesEmptyFromAXErrors() {
        func axErrorValue(_ error: AXError) -> AnyObject {
            var code = error
            return AXValueCreate(.axError, &code)!
        }

        XCTAssertEqual(OhmMacComputerScreen.decodeChildren(axErrorValue(.noValue)), [])
        XCTAssertEqual(OhmMacComputerScreen.decodeChildren(axErrorValue(.attributeUnsupported)), [])
        XCTAssertEqual(OhmMacComputerScreen.decodeChildren([] as [AXUIElement] as AnyObject), [])

        for failure: AXError in [.apiDisabled, .cannotComplete, .failure, .notImplemented, .invalidUIElement] {
            XCTAssertNil(OhmMacComputerScreen.decodeChildren(axErrorValue(failure)), "Expected nil for \(failure)")
        }
        XCTAssertNil(OhmMacComputerScreen.decodeChildren(NSNull()))
    }

    func testFilePanelRoutesToTheClientsServiceEvenWhenOnlyTheSheetIsOnScreen() {
        let sheet = CGRect(x: 10, y: 30, width: 600, height: 480)
        let service: pid_t = 71
        func window(_ id: CGWindowID, pid: pid_t, visible: Bool) -> OhmMacComputerWindow {
            OhmMacComputerWindow(id: id, pid: pid, layer: 0, bounds: sheet, title: nil, isOnScreen: visible)
        }
        let proxy = window(1, pid: 42, visible: true)
        let unrelated = window(2, pid: 72, visible: true)
        let input = window(3, pid: service, visible: false)
        let windows = [unrelated, proxy, input]
        func route(
            _ candidates: [OhmMacComputerWindow], focused: CGWindowID? = nil, floating: Bool = false,
            bounds: CGRect? = nil
        ) -> OhmMacComputerWindow? {
            OhmMacComputerScreen.panelWindow(
                candidates, servicePID: service, matching: bounds ?? sheet, focusedID: focused, floating: floating)
        }

        XCTAssertEqual(route(windows), input)
        XCTAssertNil(route(windows, focused: unrelated.id, floating: true))
        XCTAssertNil(route(windows, focused: input.id, bounds: sheet.offsetBy(dx: 100, dy: 0)))
        let other = window(4, pid: service, visible: true)
        XCTAssertNil(route(windows + [other]))
        XCTAssertEqual(route(windows + [other], focused: input.id), input)
        XCTAssertEqual(route([other], focused: other.id, floating: true, bounds: .zero), other)
        XCTAssertNil(route([other], floating: true, bounds: .zero))
    }

    func testSelectTargetWindowRespectsWindowLease() {
        let pid: pid_t = 42
        let sharedPoint = CGPoint(x: 100, y: 100)
        let outsidePoint = CGPoint(x: 500, y: 500)
        let frontOther = OhmMacComputerWindow(
            id: 2, pid: pid, layer: 0, bounds: CGRect(x: 0, y: 0, width: 600, height: 600),
            title: "Other", isOnScreen: true)
        let leased = OhmMacComputerWindow(
            id: 1, pid: pid, layer: 0, bounds: CGRect(x: 0, y: 0, width: 200, height: 200),
            title: "Leased", isOnScreen: true)

        XCTAssertEqual(
            OhmMacComputerScreen.selectTargetWindow(
                targetWindowID: leased.id, pid: pid, onScreen: [frontOther, leased], allOfPID: [leased, frontOther],
                where: { $0.bounds.contains(sharedPoint) }),
            leased)
        XCTAssertNil(
            OhmMacComputerScreen.selectTargetWindow(
                targetWindowID: leased.id, pid: pid, onScreen: [frontOther, leased], allOfPID: [leased, frontOther],
                where: { $0.bounds.contains(outsidePoint) }))
        XCTAssertNil(
            OhmMacComputerScreen.selectTargetWindow(
                targetWindowID: 99, pid: pid, onScreen: [frontOther, leased], allOfPID: [leased, frontOther],
                where: { $0.bounds.contains(sharedPoint) }))
        XCTAssertEqual(
            OhmMacComputerScreen.selectTargetWindow(
                targetWindowID: nil, pid: pid, onScreen: [frontOther, leased], allOfPID: [leased, frontOther],
                where: { $0.bounds.contains(sharedPoint) }),
            frontOther)
    }

    func testForegroundMutexCancellationAndQueueOrderAvoidDeadlock() async throws {
        let mutex = ForegroundMutex()
        let holder = UUID()
        let cancelledOwner = UUID()
        let nextOwner = UUID()
        let computer = OhmMacComputer.shared
        let pid: pid_t = 900_011
        defer { computer.removeResources(for: pid) }

        try mutex.acquireSync(owner: holder)
        let cancelFlag = Mutex(false)
        let waitTask = Task.detached {
            do {
                try mutex.acquireSync(owner: cancelledOwner, isCancelled: { cancelFlag.withLock { $0 } })
                return false
            } catch is CancellationError {
                return true
            }
        }
        try await Task.sleep(for: .milliseconds(20))
        cancelFlag.withLock { $0 = true }
        let wasCancelled = try await waitTask.value
        XCTAssertTrue(wasCancelled)
        mutex.release(owner: holder)

        // Cancelled waiter must not leak the mutex.
        try mutex.withSyncLock(owner: nextOwner) {}

        // Queue-before-ForegroundMutex ordering avoids AB-BA deadlock between background escalation and front actions.
        let entered = DispatchSemaphore(value: 0)
        let proceed = DispatchSemaphore(value: 0)
        let owner1 = UUID()
        let owner2 = UUID()
        let bgTask = Task.detached {
            try await computer.run(on: pid) { isCancelled in
                entered.signal()
                _ = proceed.wait(timeout: .now() + .seconds(2))
                defer { mutex.releaseAll(owner: owner1) }
                try mutex.acquireSync(owner: owner1, isCancelled: isCancelled)
                Thread.sleep(forTimeInterval: 0.02)
                return "bg"
            }
        }
        XCTAssertEqual(entered.wait(timeout: .now() + .seconds(2)), .success)
        let fgTask = Task.detached {
            try await computer.run(on: pid) { isCancelled in
                defer { mutex.releaseAll(owner: owner2) }
                try mutex.acquireSync(owner: owner2, isCancelled: isCancelled)
                return "fg"
            }
        }
        try await Task.sleep(for: .milliseconds(20))
        proceed.signal()
        let values = try await (bgTask.value, fgTask.value)
        XCTAssertEqual(values.0, "bg")
        XCTAssertEqual(values.1, "fg")
    }

    func testPerPIDQueuesRunDistinctAppsConcurrently() async throws {
        let computer = OhmMacComputer.shared
        let pidA: pid_t = 900_001
        let pidB: pid_t = 900_002
        defer {
            computer.removeResources(for: pidA)
            computer.removeResources(for: pidB)
        }
        let enteredA = DispatchSemaphore(value: 0)
        let enteredB = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        let overlap = Mutex(0)
        let maxOverlap = Mutex(0)

        func runWork(pid: pid_t, entered: DispatchSemaphore, other: DispatchSemaphore) async throws -> Bool {
            try await computer.run(on: pid) { _ in
                let screen = MinimalFakeScreen()
                let hand = ComputerHand(screen: screen, name: "App\(pid)", pid: pid) { "r1" }
                _ = try hand.click(1)
                let now = overlap.withLock { value -> Int in
                    value += 1
                    return value
                }
                maxOverlap.withLock { $0 = max($0, now) }
                entered.signal()
                let bothEntered = other.wait(timeout: .now() + .seconds(2)) == .success
                release.signal()
                _ = release.wait(timeout: .now() + .seconds(2))
                overlap.withLock { $0 -= 1 }
                return bothEntered
            }
        }

        async let first = runWork(pid: pidA, entered: enteredA, other: enteredB)
        async let second = runWork(pid: pidB, entered: enteredB, other: enteredA)
        let results = try await (first, second)
        XCTAssertTrue(results.0 && results.1, "Distinct PID queues must overlap in parallel")
        XCTAssertEqual(maxOverlap.withLock { $0 }, 2)
    }

    func testForegroundMutexSerializesInFIFOOrderAndAllowsReentrancy() async throws {
        let mutex = ForegroundMutex()
        let activeCount = Mutex(0)
        let maxActive = Mutex(0)
        let order = Mutex<[Int]>([])
        let firstEntered = AsyncStream<Void>.makeStream()
        let releaseFirst = AsyncStream<Void>.makeStream()

        let task1 = Task.detached {
            let owner = UUID()
            try await mutex.withLock(owner: owner) {
                let current = activeCount.withLock {
                    $0 += 1
                    return $0
                }
                maxActive.withLock { $0 = max($0, current) }
                order.withLock { $0.append(1) }
                // Re-entrant acquisition by the same owner must not deadlock.
                try mutex.withSyncLock(owner: owner) {
                    XCTAssertEqual(activeCount.withLock { $0 }, 1)
                }
                firstEntered.continuation.yield()
                for await _ in releaseFirst.stream { break }
                activeCount.withLock { $0 -= 1 }
            }
        }

        for await _ in firstEntered.stream { break }

        let task2 = Task.detached {
            try await mutex.withLock {
                let current = activeCount.withLock {
                    $0 += 1
                    return $0
                }
                maxActive.withLock { $0 = max($0, current) }
                order.withLock { $0.append(2) }
                try await Task.sleep(for: .milliseconds(25))
                activeCount.withLock { $0 -= 1 }
            }
        }
        try await Task.sleep(for: .milliseconds(20))

        let task3 = Task.detached {
            try await mutex.withLock {
                let current = activeCount.withLock {
                    $0 += 1
                    return $0
                }
                maxActive.withLock { $0 = max($0, current) }
                order.withLock { $0.append(3) }
                activeCount.withLock { $0 -= 1 }
            }
        }
        try await Task.sleep(for: .milliseconds(20))

        releaseFirst.continuation.yield()
        releaseFirst.continuation.finish()

        try await task1.value
        try await task2.value
        try await task3.value

        XCTAssertEqual(maxActive.withLock { $0 }, 1)
        XCTAssertEqual(order.withLock { $0 }, [1, 2, 3])
    }

    func testWindowLeasesIsolateWindowsAndKeepMultipleAppsActive() {
        let usedApps = OhmUsedApps.shared
        let agentA = UUID()
        let agentB = UUID()
        let appOne = ComputerApp(name: "TestNotes", bundleID: "test.ohm.notes")
        let appTwo = ComputerApp(name: "TestMail", bundleID: "test.ohm.mail")
        let window1: CGWindowID = 9_900_001
        let window2: CGWindowID = 9_900_002
        defer {
            usedApps.rest(agentA)
            usedApps.rest(agentB)
            for used in usedApps.apps(of: agentA) { usedApps.remove(used) }
            for used in usedApps.apps(of: agentB) { usedApps.remove(used) }
        }

        // Same window rejected across two agents.
        XCTAssertTrue(usedApps.claim(windowID: window1, by: agentA, bundleID: appOne.bundleID, pid: 101))
        XCTAssertFalse(usedApps.claim(windowID: window1, by: agentB, bundleID: appOne.bundleID, pid: 101))
        XCTAssertTrue(usedApps.inUse(window1, excluding: agentB))
        XCTAssertFalse(usedApps.inUse(window1, excluding: agentA))

        // Distinct window (same bundleID/PID) succeeds concurrently.
        XCTAssertTrue(usedApps.claim(windowID: window2, by: agentB, bundleID: appOne.bundleID, pid: 101))
        usedApps.release(by: agentA, windowID: window1)
        XCTAssertFalse(usedApps.inUse(window1))
        XCTAssertTrue(usedApps.inUse(window2, excluding: agentA))

        // Multiple apps used by one agent stay `.working` together (no `other.rest()`).
        usedApps.use(appOne, by: agentA) {}
        usedApps.use(appTwo, by: agentA) {}
        let phases = usedApps.apps(of: agentA).map(\.phase)
        XCTAssertEqual(phases.count, 2)
        XCTAssertTrue(phases.allSatisfy { $0 == .working })
    }

    func testWindowShareIgnoresStaleStreamStopAndEmptyReadNeverTouchesClipboard() throws {
        var stops = 0
        let share = OhmWindowShare { stops += 1 }
        let streamA = FakeShareStream()
        let streamB = FakeShareStream()
        share.installStream(streamA, for: 1)
        share.installStream(streamB, for: 2)

        // Stopping stale stream A must not clear active stream B or trigger onStop.
        share.handleStreamStop(streamA, isUserStopped: true)
        XCTAssertEqual(stops, 0)
        XCTAssertTrue(share.stream === streamB)
        XCTAssertEqual(share.window, 2)

        // User stopping active stream B clears it and calls onStop once.
        share.handleStreamStop(streamB, isUserStopped: true)
        XCTAssertEqual(stops, 1)
        XCTAssertNil(share.stream)
        XCTAssertNil(share.window)

        // Empty AX selection throws without invoking copy shortcut or touching pasteboard.
        let screen = MinimalFakeScreen()
        let hand = ComputerHand(screen: screen, name: "EmptyApp", pid: 42) { "e1" }
        let beforeCount = NSPasteboard.general.changeCount
        XCTAssertThrowsError(try OhmMacComputer.readText(from: nil, using: hand))
        XCTAssertEqual(screen.menuCopyCount, 0)
        XCTAssertEqual(NSPasteboard.general.changeCount, beforeCount)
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

    func testAdHocStageEndsAfterIdleTimeout() async throws {
        let binding = WebKitEngineBinding()
        let webView = BrowserDesktopWebView(frame: .zero, configuration: WKWebViewConfiguration())
        let page = WebKitEnginePage(
            id: UUID(), profileID: UUID(), webView: webView, contentRuleLists: [], ownsUserContentController: true)
        binding.pages[page.id] = .init(value: page)
        let agents = binding.enginePages.agents
        agents.adHocStageIdleTimeout = .milliseconds(80)
        defer { agents.leave(page) }

        XCTAssertTrue(agents.hover(HoverPage(pageID: page.id, inputID: UUID(), point: PagePoint(x: 10, y: 10))))
        XCTAssertTrue(agents.hasStage(for: page.id))
        XCTAssertNotNil(webView.window)

        // Wait for the 1s acting window plus the 80ms ad-hoc idle timeout.
        for _ in 0..<120 where agents.hasStage(for: page.id) {
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertFalse(agents.hasStage(for: page.id))
        XCTAssertNil(webView.window)

        // Subsequent input transparently re-stages the detached web view.
        XCTAssertTrue(agents.hover(HoverPage(pageID: page.id, inputID: UUID(), point: PagePoint(x: 12, y: 12))))
        XCTAssertTrue(agents.hasStage(for: page.id))
        XCTAssertNotNil(webView.window)
    }

    func testExplicitHoldSurvivesAdHocIdleTimeoutUntilReleased() async throws {
        let binding = WebKitEngineBinding()
        let webView = BrowserDesktopWebView(frame: .zero, configuration: WKWebViewConfiguration())
        let page = WebKitEnginePage(
            id: UUID(), profileID: UUID(), webView: webView, contentRuleLists: [], ownsUserContentController: true)
        binding.pages[page.id] = .init(value: page)
        let agents = binding.enginePages.agents
        agents.adHocStageIdleTimeout = .milliseconds(80)
        defer { agents.leave(page) }

        // Start with an ad-hoc stage, then promote it to an explicit rendering hold.
        XCTAssertTrue(agents.hover(HoverPage(pageID: page.id, inputID: UUID(), point: PagePoint(x: 10, y: 10))))
        XCTAssertTrue(agents.hold(HoldPageRendering(pageID: page.id, held: true, width: 800, height: 600)))

        try await Task.sleep(for: .milliseconds(1200))
        for _ in 0..<120 where agents.isActing(in: page.id) { try await Task.sleep(for: .milliseconds(25)) }
        XCTAssertTrue(agents.hasStage(for: page.id))
        XCTAssertNotNil(webView.window)

        XCTAssertTrue(agents.hold(HoldPageRendering(pageID: page.id, held: false, width: 0, height: 0)))
        XCTAssertFalse(agents.hasStage(for: page.id))
        XCTAssertNil(webView.window)
    }

    func testBridgeRenderingHoldReleasesAfterIdleAndReacquires() async throws {
        let app = try BrowserMacApplication()
        let bridge = OhmOhmBrowserBridge(application: app)
        bridge.renderingHoldIdleTimeout = .milliseconds(80)
        let space = try XCTUnwrap(app.browser.shownSpace)
        let url = try XCTUnwrap(URL(string: "https://example.com/"))
        let tabID = try XCTUnwrap(app.browser.openNewTab(url: url, in: space.id, selecting: false))
        defer { bridge.release() }

        _ = try bridge.page(tabID)
        XCTAssertTrue(bridge.hasRenderingHold(for: tabID))
        XCTAssertTrue(bridge.hasResidencyHold(for: tabID))

        // While a script is executing, the idle timer must keep both holds alive.
        bridge.isRunningScript = true
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertTrue(bridge.hasRenderingHold(for: tabID))
        XCTAssertTrue(bridge.hasResidencyHold(for: tabID))

        // Once the script ends and idle timers refresh, both holds release cleanly.
        bridge.isRunningScript = false
        bridge.refreshHoldIdleTimers()
        for _ in 0..<80 where bridge.hasRenderingHold(for: tabID) || bridge.hasResidencyHold(for: tabID) {
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertFalse(bridge.hasRenderingHold(for: tabID))
        XCTAssertFalse(bridge.hasResidencyHold(for: tabID))

        // Subsequent tool access transparently re-acquires both holds.
        _ = try bridge.page(tabID)
        XCTAssertTrue(bridge.hasRenderingHold(for: tabID))
        XCTAssertTrue(bridge.hasResidencyHold(for: tabID))
    }

    func testAHoldLetGoDuringInputKeepsTheStageUntilTheInputEnds() async throws {
        let binding = WebKitEngineBinding()
        let webView = BrowserDesktopWebView(frame: .zero, configuration: WKWebViewConfiguration())
        let page = WebKitEnginePage(
            id: UUID(), profileID: UUID(), webView: webView, contentRuleLists: [], ownsUserContentController: true)
        binding.pages[page.id] = .init(value: page)
        let agents = binding.enginePages.agents
        defer { agents.leave(page) }

        XCTAssertTrue(agents.hold(HoldPageRendering(pageID: page.id, held: true, width: 800, height: 600)))
        XCTAssertTrue(agents.hover(HoverPage(pageID: page.id, inputID: UUID(), point: PagePoint(x: 10, y: 10))))
        XCTAssertTrue(agents.isActing(in: page.id))
        XCTAssertTrue(agents.hold(HoldPageRendering(pageID: page.id, held: false, width: 0, height: 0)))
        XCTAssertTrue(agents.hasStage(for: page.id))
        XCTAssertNotNil(webView.window)

        // The stage goes with the input, well before the ten seconds one of its own would have.
        for _ in 0..<160 where agents.isActing(in: page.id) { try await Task.sleep(for: .milliseconds(25)) }
        XCTAssertFalse(agents.isActing(in: page.id))
        XCTAssertFalse(agents.hasStage(for: page.id))
        XCTAssertNil(webView.window)
    }

    func testALongScriptKeepsItsPageRenderingUntilItEnds() async throws {
        let app = try BrowserMacApplication()
        let bridge = OhmOhmBrowserBridge(application: app)
        bridge.renderingHoldIdleTimeout = .milliseconds(80)
        defer { bridge.release() }
        let server = try await OhmHiddenCopyTests.Server(html: "<title>Slow</title><p>Slow</p>")
        defer { server.listener.cancel() }
        let tabID = try await bridge.openTab(url: server.url, background: true).id

        let running = Task {
            try await bridge.evaluateScript(
                tabID: tabID, expression: "await new Promise((done) => setTimeout(() => done('over'), 900))")
        }
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertTrue(bridge.hasRenderingHold(for: tabID))
        let result = try await running.value
        XCTAssertEqual(result, "over")
        for _ in 0..<80 where bridge.hasRenderingHold(for: tabID) { try await Task.sleep(for: .milliseconds(25)) }
        XCTAssertFalse(bridge.hasRenderingHold(for: tabID))
    }

    func testALocalPagesWatchKeepsToItsDocumentAndEndsWhenThePageLeaves() async throws {
        let app = try BrowserMacApplication()
        // Local dev pages are watched for Ask alone.
        app.ohm.activate()
        let bridge = OhmOhmBrowserBridge(application: app)
        defer { bridge.release() }
        let server = try await OhmHiddenCopyTests.Server(html: "<p>Local</p>")
        defer { server.listener.cancel() }
        let space = try XCTUnwrap(app.browser.shownSpace)
        let tabID = try XCTUnwrap(app.browser.openNewTab(url: server.url, in: space.id, selecting: true))
        let page = try bridge.page(tabID)
        func waitUntil(_ what: String, _ isTrue: () -> Bool) async throws {
            for _ in 0..<200 where !isTrue() { try await Task.sleep(for: .milliseconds(25)) }
            XCTAssertTrue(isTrue(), what)
        }
        func fail(_ message: String) async throws {
            _ = try await page.webView.evaluateJavaScript("setTimeout(() => { throw new Error('\(message)') }); 1")
        }
        func isKept(_ message: String) -> Bool {
            page.enginePage.console(after: 0).messages.contains { $0.text.contains(message) }
        }
        try await waitUntil("the local page commits") { page.committedNavigationCount == 1 && !page.live.isLoading }
        XCTAssertTrue(bridge.shouldKeepTelemetryAlive(for: tabID))

        // An error the first document met is never told of the second.
        try await fail("first-document")
        try await waitUntil("the first error is kept") { isKept("first-document") }
        page.webView.load(URLRequest(url: server.url))
        try await waitUntil("the second document commits") {
            page.committedNavigationCount == 2 && !page.live.isLoading
        }
        try await fail("second-document")
        try await waitUntil("the second error is kept") { isKept("second-document") }
        let told = await bridge.newDevErrors(for: tabID)
        XCTAssertTrue(told.contains { $0.contains("second-document") }, "\(told)")
        XCTAssertFalse(told.contains { $0.contains("first-document") }, "\(told)")
        let again = await bridge.newDevErrors(for: tabID)
        XCTAssertEqual(again, [])

        // The turn ends, the page goes on being watched for being local, and stops once it goes elsewhere.
        bridge.release()
        XCTAssertNil(page.agentDesk)
        XCTAssertTrue(isKept("second-document"))
        page.webView.loadHTMLString("<p>Outside</p>", baseURL: URL(string: "https://outside.example/"))
        try await waitUntil("the outside page commits") {
            page.committedNavigationCount == 3 && !page.live.isLoading
        }
        try await fail("outside-unwatched")
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(page.enginePage.console(after: 0).messages.map(\.text), [])
        let outside = await bridge.newDevErrors(for: tabID)
        XCTAssertEqual(outside, [])

        // An agent that comes back watches again.
        bridge.begin()
        _ = try bridge.page(tabID)
        try await fail("outside-watched")
        try await waitUntil("the agent's own watch starts again") { isKept("outside-watched") }
    }

    func testNumbersAPageMakesUpAreKeptWithinWhatFits() throws {
        func kept(_ numbers: String) throws -> PageNetworkRequest {
            let posted = Data(#"{"kind":"network","url":"http://localhost/a",\#(numbers)}"#.utf8)
            let message = try JSONDecoder().decode(WebKitAgentActivityMessage.self, from: posted)
            var activity = WebKitPageAgents.Activity()
            message.kind.keep(message, in: &activity)
            return try XCTUnwrap(activity.network.filter { _ in true }.first)
        }
        for number in ["1e300", "-1e300", "9223372036854775808"] {
            let request = try kept(#""bytes":\#(number),"start":\#(number),"duration":-1"#)
            XCTAssertEqual(request.bytes, 0, number)
            XCTAssertEqual(request.duration, 0, number)
            XCTAssertLessThan(abs(request.started.timeIntervalSinceNow), 60, number)
        }
        let plain = try kept(#""bytes":12.4,"start":1000,"duration":3"#)
        XCTAssertEqual(plain.bytes, 12)
        XCTAssertEqual(plain.duration, 3)
        XCTAssertEqual(plain.started, Date(timeIntervalSince1970: 1))
    }

    func testEvaluateSanitizesNonFiniteNumbersWithoutCrashing() async throws {
        let binding = WebKitEngineBinding()
        let webView = BrowserDesktopWebView(frame: CGRect(x: 0, y: 0, width: 400, height: 300))
        let loaded = NavigationWait()
        webView.navigationDelegate = loaded
        webView.loadHTMLString("<!doctype html><p>ok</p>", baseURL: URL(string: "https://example.com"))
        await loaded.value()
        let page = WebKitEnginePage(
            id: UUID(), profileID: UUID(), webView: webView, contentRuleLists: [], ownsUserContentController: true)
        binding.pages[page.id] = .init(value: page)
        var results: [UUID: PageScriptEvaluated] = [:]
        let agents = WebKitPageAgents(pages: binding.enginePages) { presentation in
            if case .pageScriptEvaluated(let answer) = presentation { results[answer.evaluationID] = answer }
        }
        defer { agents.leave(page) }

        func eval(_ source: String) async throws -> PageScriptEvaluated {
            let id = UUID()
            XCTAssertTrue(
                agents.evaluate(
                    EvaluatePageScript(pageID: page.id, evaluationID: id, source: source, world: .page)))
            for _ in 0..<80 where results[id] == nil { try await Task.sleep(for: .milliseconds(25)) }
            return try XCTUnwrap(results[id])
        }

        let topNaN = try await eval("return NaN;")
        XCTAssertNil(topNaN.error)
        XCTAssertEqual(topNaN.json, "null")

        let nested = try await eval("return { bad: NaN, inf: Infinity, ok: 42 };")
        XCTAssertNil(nested.error)
        let data = try XCTUnwrap(nested.json?.data(using: .utf8))
        let parsed = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(parsed["ok"] as? Int, 42)
        XCTAssertTrue(parsed["bad"] is NSNull)
        XCTAssertTrue(parsed["inf"] is NSNull)
    }

    func testStageConfigureUpdatesSizeAndAppearanceAndResetsOnEnd() async throws {
        let webView = BrowserDesktopWebView(frame: .zero, configuration: WKWebViewConfiguration())
        let originalAppearance = webView.appearance
        let stage = WebKitAgentStage(for: webView, size: CGSize(width: 1200, height: 800))
        let loaded = NavigationWait()
        webView.navigationDelegate = loaded
        webView.loadHTMLString("<!doctype html><p>responsive</p>", baseURL: URL(string: "https://stage.example/"))
        await loaded.value()

        let dark = try XCTUnwrap(NSAppearance(named: .darkAqua))
        XCTAssertTrue(
            WebKitPageAgents.configureStage(for: webView, size: CGSize(width: 390, height: 844), appearance: dark))
        XCTAssertEqual(webView.frame.size, CGSize(width: 390, height: 844))
        XCTAssertEqual(webView.window?.contentLayoutRect.size, CGSize(width: 390, height: 844))
        XCTAssertEqual(webView.appearance?.name, .darkAqua)
        XCTAssertEqual(webView.window?.appearance?.name, .darkAqua)

        let darkProbe =
            try await webView.callAsyncJavaScript(
                "await new Promise((r) => requestAnimationFrame(() => requestAnimationFrame(r))); return [innerWidth, innerHeight, matchMedia('(prefers-color-scheme: dark)').matches];",
                contentWorld: .page) as? [Any]
        XCTAssertEqual(darkProbe?[0] as? Int, 390)
        XCTAssertEqual(darkProbe?[1] as? Int, 844)
        XCTAssertEqual(darkProbe?[2] as? Bool, true)

        let light = try XCTUnwrap(NSAppearance(named: .aqua))
        stage.configure(size: nil, appearance: light)
        XCTAssertEqual(webView.appearance?.name, .aqua)
        XCTAssertEqual(webView.window?.appearance?.name, .aqua)
        let lightMatches =
            try await webView.callAsyncJavaScript(
                "await new Promise((r) => requestAnimationFrame(() => requestAnimationFrame(r))); return matchMedia('(prefers-color-scheme: light)').matches;",
                contentWorld: .page) as? Bool
        XCTAssertEqual(lightMatches, true)

        stage.end()
        XCTAssertNil(webView.window)
        XCTAssertEqual(webView.appearance?.name, originalAppearance?.name)
        XCTAssertFalse(
            WebKitPageAgents.configureStage(for: webView, size: CGSize(width: 500, height: 500), appearance: dark))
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

private final class FakeShareStream: WindowShareStream, @unchecked Sendable {
    func updateContentFilter(_ contentFilter: SCContentFilter) async throws {}
    func stopCapture() async throws {}
}

private final class MinimalFakeScreen: ComputerScreen {
    var isInFront = false
    var isInSight = true
    var focused: Int? = 1
    var defaultButton: Int?
    var menuBar: Int?
    var hasOpenedSomething = false
    var menuCopyCount = 0
    private var presses = 0

    func roots() -> [Int] { [1] }
    func read(_ element: Int) -> ComputerReading<Int>? {
        guard element == 1 else { return nil }
        var reading = ComputerReading<Int>(role: "AXButton", name: "Action")
        reading.frame = CGRect(x: 0, y: 0, width: 40 + presses, height: 20)
        return reading
    }
    func describeFully() -> Bool { false }
    func press(_ element: Int) -> Bool {
        presses += 1
        return true
    }
    func select(_ element: Int) -> Bool { false }
    func isSelected(_ element: Int) -> Bool { false }
    func perform(_ action: ComputerControlAction, on element: Int) -> Bool { false }
    func reveal(_ element: Int) -> Bool { false }
    func scroll(_ element: Int, _ direction: ComputerDirection) -> Bool { false }
    func set(_ element: Int, to value: String) -> Bool { false }
    func selectText(_ text: String?, in element: Int) -> Bool { false }
    func selectedText(in element: Int) -> String? { nil }
    func selectedRange(in element: Int) -> NSRange? { nil }
    func parent(of element: Int) -> Int? { nil }
    func focus(_ element: Int) -> Bool { false }
    func value(of element: Int) -> String? { nil }
    func isSecure(_ element: Int) -> Bool { false }
    func insert(_ text: String, into element: Int) -> Bool { false }
    func pressMenuItem(for stroke: ComputerStroke) -> Bool {
        if stroke == .copy { menuCopyCount += 1 }
        return false
    }
    func send(_ text: String) throws {}
    func send(_ stroke: ComputerStroke) throws {}
    func postDrag(from start: CGPoint, to end: CGPoint, flags: UInt64) -> Bool { false }
    func post(_ click: ComputerClick, at point: CGPoint, on element: Int?) throws -> Bool { false }
    func bringForward(for element: Int?) throws {}
    func stepBack() {}
    func click(at point: CGPoint, _ click: ComputerClick) throws {}
    func drag(from start: CGPoint, to end: CGPoint, flags: UInt64) throws {}
    func show(_ gesture: ComputerGesture, at frame: CGRect) {}
    func element(at point: CGPoint) -> Int? { 1 }
    func pause(_ seconds: Double) {}
}
