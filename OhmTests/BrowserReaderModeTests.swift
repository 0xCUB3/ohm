import WebKit
import XCTest

@testable import Ohm

@MainActor
final class BrowserReaderModeTests: XCTestCase {
    func testActivateInstallsPrintLayoutAndPagehideDeactivates() async throws {
        let web = try await fixture()
        let document = BrowserContentReaderModeDocument(webView: web, translation: BrowserPageTranslation())
        let evaluate: BrowserContentReaderModeDocument.Evaluate = { body, arguments in
            try await web.callAsyncJavaScript(
                body,
                arguments: arguments,
                in: nil,
                contentWorld: BrowserReaderModeController.contentWorld
            )
        }

        try await document.activateReaderMode()

        let activeSnapshot = try await BrowserContentReaderModeDocument.snapshot(evaluate: evaluate)
        XCTAssertTrue(activeSnapshot.isActive)

        let activeState =
            try await web.evaluateJavaScript(
                """
                (() => {
                  const host = document.getElementById("ohm-reader-mode-host");
                  const rules = document.adoptedStyleSheets
                    .flatMap((sheet) => Array.from(sheet.cssRules, (rule) => rule.cssText))
                    .join("\\n");
                  return {
                    hasHost: Boolean(host),
                    position: host?.style.getPropertyValue("position") || "",
                    overflowY: document.documentElement.style.getPropertyValue("overflow-y"),
                    bodyInert: document.body.inert,
                    sheetCount: document.adoptedStyleSheets.length,
                    rules
                  };
                })()
                """
            ) as? [String: Any]

        XCTAssertEqual(activeState?["hasHost"] as? Bool, true)
        XCTAssertEqual(activeState?["bodyInert"] as? Bool, true)
        XCTAssertEqual(activeState?["sheetCount"] as? Int, 1)
        XCTAssertTrue((activeState?["position"] as? String)?.contains("--ohm-reader-position") == true)
        XCTAssertTrue((activeState?["overflowY"] as? String)?.contains("--ohm-reader-root-overflow") == true)
        let rules = activeState?["rules"] as? String ?? ""
        XCTAssertTrue(rules.contains("@media print"))
        XCTAssertTrue(rules.contains("body[inert]"))
        XCTAssertTrue(rules.contains("--ohm-reader-position: static"))

        _ = try await web.evaluateJavaScript("window.dispatchEvent(new Event('pagehide'));")

        let restoredSnapshot = try await BrowserContentReaderModeDocument.snapshot(evaluate: evaluate)
        XCTAssertFalse(restoredSnapshot.isActive)

        let restoredState =
            try await web.evaluateJavaScript(
                """
                ({
                  hasHost: Boolean(document.getElementById("ohm-reader-mode-host")),
                  bodyInert: document.body.inert,
                  overflowX: document.documentElement.style.getPropertyValue("overflow-x"),
                  overflowY: document.documentElement.style.getPropertyValue("overflow-y"),
                  sheetCount: document.adoptedStyleSheets.length
                })
                """
            ) as? [String: Any]

        XCTAssertEqual(restoredState?["hasHost"] as? Bool, false)
        XCTAssertEqual(restoredState?["bodyInert"] as? Bool, false)
        XCTAssertEqual(restoredState?["overflowX"] as? String, "")
        XCTAssertEqual(restoredState?["overflowY"] as? String, "scroll")
        XCTAssertEqual(restoredState?["sheetCount"] as? Int, 0)
    }

    func testActivateKeepsDeferredImagesDropsHiddenContentAndTakesTheKeyboard() async throws {
        let web = try await fixture(
            extra: """
                <nav><p>Navigation clutter</p></nav>
                <p hidden>Hidden clutter</p>
                <p style="display: none">Undisplayed clutter</p>
                <p hidden="until-found">Folded section</p>
                <img id="shown" data-src="/unused.jpg">
                <script>
                const drawing = "<svg xmlns='http://www.w3.org/2000/svg' width='300' height='80'/>";
                shown.src = URL.createObjectURL(new Blob([drawing], { type: "image/svg+xml" }));
                </script>
                <img src="data:image/gif;base64,R0lGODlhAQABAAAAACw=" data-src="/deferred.jpg">
                <img data-srcset="/small,1.jpg 320w, /large,1.jpg 1280w,/medium,1.jpg 640w">
                """)
        let document = BrowserContentReaderModeDocument(webView: web, translation: BrowserPageTranslation())
        // Reader's shadow root is closed, so the test keeps hold of it as it is made.
        _ = try await evaluate(
            """
            const attachShadow = Element.prototype.attachShadow;
            Element.prototype.attachShadow = function (options) {
              return globalThis.readerRoot = attachShadow.call(this, options);
            };
            """, in: web)

        try await document.activateReaderMode()

        let sources = "return Array.from(readerRoot.querySelectorAll('img'), (image) => image.src)"
        let images = try await evaluate(sources, in: web) as? [String] ?? []
        XCTAssertEqual(images.first?.hasPrefix("blob:"), true)
        XCTAssertEqual(
            images.dropFirst(), ["https://reader.ohm.test/deferred.jpg", "https://reader.ohm.test/large,1.jpg"])
        let text = try await evaluate("return readerRoot.querySelector('.article').textContent", in: web) as? String
        XCTAssertEqual(text?.contains("clutter"), false)
        XCTAssertEqual(text?.contains("Folded section"), true)
        let focused = try await evaluate("return document.activeElement.id", in: web)
        XCTAssertEqual(focused as? String, "ohm-reader-mode-host")
    }

    private func evaluate(_ body: String, in web: WKWebView) async throws -> Any? {
        try await web.callAsyncJavaScript(
            body, arguments: [:], in: nil, contentWorld: BrowserReaderModeController.contentWorld)
    }

    private func fixture(extra: String = "") async throws -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 800, height: 600), configuration: configuration)
        web.loadHTMLString(
            """
            <html style="overflow-y: scroll"><body><article>
            <h1>Reader Print Fixture</h1>
            <p>This first paragraph contains enough prose for the Reader Mode article extractor to recognize the page as a readable article document across both WebKit and Chromium hosts.</p>
            <p>This second paragraph continues the article with additional body text so that the combined character count and paragraph count comfortably satisfy the Reader Mode thresholds.</p>
            <p>This third paragraph finishes the fixture article and verifies that print layout rules apply while active and that navigating away into bfcache restores the original page state cleanly.</p>
            \(extra)
            </article></body></html>
            """,
            baseURL: URL(string: "https://reader.ohm.test")
        )
        try await waitForLoad(web)
        return web
    }

    private func waitForLoad(_ web: WKWebView) async throws {
        for _ in 0..<100 {
            if !web.isLoading, (try? await web.evaluateJavaScript("document.readyState")) as? String == "complete" {
                return
            }
            try await Task.sleep(for: .milliseconds(30))
        }
        XCTFail("Reader Mode fixture did not load")
    }
}
