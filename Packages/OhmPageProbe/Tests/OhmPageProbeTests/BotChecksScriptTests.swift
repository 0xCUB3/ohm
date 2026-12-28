import Foundation
import Testing
import WebKit

@testable import OhmPageProbe

@Suite("Bot-check stealth and challenge scripts")
@MainActor
struct BotChecksScriptTests {
    private final class LoadWaiter: NSObject, WKNavigationDelegate {
        private var continuation: CheckedContinuation<Void, Never>?

        func load(_ html: String, in webView: WKWebView) async {
            webView.navigationDelegate = self
            await withCheckedContinuation { continuation in
                self.continuation = continuation
                webView.loadHTMLString(html, baseURL: URL(string: "https://example.com"))
            }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            continuation?.resume()
            continuation = nil
        }
    }

    private final class MessageHandler: NSObject, WKScriptMessageHandler {
        var messages: [[String: Any]] = []

        func userContentController(
            _ userContentController: WKUserContentController, didReceive message: WKScriptMessage
        ) {
            guard let body = message.body as? [String: Any] else { return }
            MainActor.assumeIsolated { messages.append(body) }
        }

        func waitFor(_ predicate: ([[String: Any]]) -> Bool) async throws {
            for _ in 0..<80 {
                if predicate(messages) { return }
                try await Task.sleep(for: .milliseconds(50))
            }
            Issue.record("Timed out waiting for challenge messages: \(messages)")
        }
    }

    @Test("Stealth script keeps navigator.webdriver false and hides its native marking registry")
    func stealthScriptHidesAutomationSignals() async throws {
        let channelNonce = "stealthtest1234567890abcdef"
        let key = ProbeScript.encodeJSONString(channelNonce)
        let config = WKWebViewConfiguration()
        config.userContentController.addUserScript(
            WKUserScript(
                source: ProbeScript.stealthMainWorldScript(channelNonce: channelNonce),
                injectionTime: .atDocumentStart,
                forMainFrameOnly: false,
                in: .page))
        let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 800, height: 600), configuration: config)
        await LoadWaiter().load("<!doctype html><html><body>Stealth</body></html>", in: webView)
        let report =
            try await webView.callAsyncJavaScript(
                """
                const marked = function get() {};
                const mark = globalThis[\(key)];
                mark(marked, "get");
                return {
                  webdriver: navigator.webdriver,
                  toStringSelf: Function.prototype.toString.call(Function.prototype.toString),
                  toStringMarked: Function.prototype.toString.call(marked),
                  ohmGlobals: Object.getOwnPropertyNames(globalThis).filter((name) => name.startsWith("__ohm")),
                  keyEnumerable: Object.prototype.propertyIsEnumerable.call(globalThis, \(key))
                };
                """,
                arguments: [:],
                in: nil,
                contentWorld: .page
            ) as? [String: Any]
        #expect(report?["webdriver"] as? Bool == false)
        #expect((report?["toStringSelf"] as? String ?? "").contains("[native code]"))
        #expect(report?["toStringMarked"] as? String == "function get() { [native code] }")
        #expect(report?["ohmGlobals"] as? [String] == [])
        #expect(report?["keyEnumerable"] as? Bool == false)
    }

    @Test("Challenge script detects a Turnstile widget and asks for a trusted click")
    func challengeScriptDetectsTurnstile() async throws {
        let world = WKContentWorld.world(name: "ohm.test.challenge")
        let handler = MessageHandler()
        let config = WKWebViewConfiguration()
        config.userContentController.add(handler, contentWorld: world, name: "ohmChallenge")
        config.userContentController.addUserScript(
            WKUserScript(
                source: ProbeScript.captchaChallengeScript,
                injectionTime: .atDocumentStart,
                forMainFrameOnly: false,
                in: world))
        let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 800, height: 600), configuration: config)
        await LoadWaiter().load(
            """
            <!doctype html><html><body>
              <div class="cf-turnstile" style="position:fixed;left:100px;top:100px;width:300px;height:65px"></div>
            </body></html>
            """, in: webView)
        try await handler.waitFor { messages in
            messages.contains { $0["kind"] as? String == "detected" && $0["challenge"] as? String == "turnstile" }
        }
        try await handler.waitFor { messages in
            messages.contains { $0["kind"] as? String == "click" && $0["challenge"] as? String == "turnstile" }
        }
        let click = try #require(handler.messages.first { $0["kind"] as? String == "click" })
        let x = (click["x"] as? NSNumber)?.doubleValue ?? 0
        let y = (click["y"] as? NSNumber)?.doubleValue ?? 0
        #expect(x > 100 && x < 400)
        #expect(y > 100 && y < 200)
    }
}
