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
