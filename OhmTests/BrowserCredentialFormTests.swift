import Foundation
import WebKit
import XCTest

@testable import Ohm

@MainActor
final class BrowserCredentialFormTests: XCTestCase {
    private static let loginFields: [[String: Any]] = [
        [
            "index": 0, "type": "text", "autocomplete": "username", "name": "user", "id": "", "label": "",
            "placeholder": "", "visible": true, "hasValue": true, "entered": true,
        ],
        [
            "index": 1, "type": "password", "autocomplete": "current-password", "name": "pass", "id": "", "label": "",
            "placeholder": "", "visible": true, "hasValue": true, "entered": true,
        ],
    ]

    func testFocusMessageRequiresATrustedGestureAndNeverAcceptsAPassword() throws {
        let focus: [String: Any] = [
            "version": 2, "event": "focus", "trusted": true, "formID": "form-1", "readingID": 3,
            "fields": Self.loginFields, "focusedField": 0, "values": ["0": "person@example.com"],
        ]
        let valid = try XCTUnwrap(BrowserCredentialFormMessage(body: focus))
        XCTAssertEqual(valid.event, .focus)
        XCTAssertEqual(valid.formID, "form-1")
        XCTAssertEqual(valid.readingID, 3)
        XCTAssertEqual(valid.fields.map(\.inputType), [.text, .password])
        XCTAssertEqual(valid.value(at: 0), "person@example.com")

        var untrusted = focus
        untrusted["trusted"] = false
        XCTAssertNil(BrowserCredentialFormMessage(body: untrusted))
        var unfocused = focus
        unfocused["focusedField"] = 5
        XCTAssertNil(BrowserCredentialFormMessage(body: unfocused))
        var unread = focus
        unread["readingID"] = nil
        XCTAssertNil(BrowserCredentialFormMessage(body: unread))
        var exfiltrating = focus
        exfiltrating["values"] = ["0": "person@example.com", "1": "page-tried-to-exfiltrate-this"]
        XCTAssertNil(BrowserCredentialFormMessage(body: exfiltrating))
    }

    func testHeldKeyMessageCarriesOnlyItsKey() throws {
        let key: [String: Any] = ["version": 2, "event": "key", "trusted": true, "formID": "form-1", "key": "down"]
        let message = try XCTUnwrap(BrowserCredentialFormMessage(body: key))
        XCTAssertEqual(message.key, .down)
        XCTAssertEqual(message.key?.step, 1)

        var untrusted = key
        untrusted["trusted"] = false
        XCTAssertNil(BrowserCredentialFormMessage(body: untrusted))
        var unknown = key
        unknown["key"] = "tab"
        XCTAssertNil(BrowserCredentialFormMessage(body: unknown))
        var smuggling = key
        smuggling["fields"] = Self.loginFields
        smuggling["values"] = ["1": "secret"]
        XCTAssertNil(BrowserCredentialFormMessage(body: smuggling))
    }

    func testSubmitMessageRequiresCompleteTrustedFieldsAndRedactsItsSecret() throws {
        let submit: [String: Any] = [
            "version": 2, "event": "submit", "trusted": true, "formID": "form-7", "fields": Self.loginFields,
            "values": ["0": "person", "1": "correct horse battery staple"],
            "submission": ["trigger": "submitControl", "inForm": true, "label": "Sign in"],
        ]
        let message = try XCTUnwrap(BrowserCredentialFormMessage(body: submit))
        XCTAssertEqual(message.event, .submit)
        XCTAssertEqual(message.value(at: 1), "correct horse battery staple")
        XCTAssertEqual(message.submission?.trigger, .submitControl)
        XCTAssertFalse(message.description.contains("correct horse battery staple"))
        XCTAssertTrue(message.description.contains("<redacted>"))

        var untrusted = submit
        untrusted["trusted"] = false
        XCTAssertNil(BrowserCredentialFormMessage(body: untrusted))
        var unsent = submit
        unsent["submission"] = nil
        XCTAssertNil(BrowserCredentialFormMessage(body: unsent))
        var stray = submit
        stray["values"] = ["0": "person", "9": "not a field of this form"]
        XCTAssertNil(BrowserCredentialFormMessage(body: stray))
        var older = submit
        older["version"] = 1
        XCTAssertNil(BrowserCredentialFormMessage(body: older))
    }

    func testBridgeDefersTokenReadingIDAndMutationObserverUntilNeeded() async throws {
        let configuration = WKWebViewConfiguration()
        let probeScript = WKUserScript(
            source: """
                (() => {
                  globalThis.__ohmProbe = { randomCalls: 0, observerCalls: 0 };
                  const originalGetRandomValues = globalThis.crypto.getRandomValues.bind(globalThis.crypto);
                  globalThis.crypto.getRandomValues = (array) => {
                    globalThis.__ohmProbe.randomCalls += 1;
                    return originalGetRandomValues(array);
                  };
                  const OriginalObserver = globalThis.MutationObserver;
                  globalThis.MutationObserver = function(callback) {
                    globalThis.__ohmProbe.observerCalls += 1;
                    return new OriginalObserver(callback);
                  };
                  globalThis.MutationObserver.prototype = OriginalObserver.prototype;
                })();
                """,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true,
            in: BrowserCredentialContentBridge.contentWorld
        )
        configuration.userContentController.addUserScript(probeScript)
        _ = BrowserCredentialContentBridge.install(in: configuration.userContentController) { _ in }
        let webView = WKWebView(frame: .init(x: 0, y: 0, width: 800, height: 600), configuration: configuration)
        let waiter = CredentialBridgeNavigationWaiter(webView: webView)
        try await waiter.load(
            simulatedRequest: URLRequest(url: URL(string: "https://forms.ohm.test/")!),
            responseHTML: "<!doctype html><html><body><p>No forms here.</p></body></html>"
        )

        let before = try await webView.callAsyncJavaScript(
            "return { ...globalThis.__ohmProbe };",
            arguments: [:],
            in: nil,
            contentWorld: BrowserCredentialContentBridge.contentWorld
        )
        let beforeProbe = try XCTUnwrap(before as? [String: Any])
        XCTAssertEqual(beforeProbe["randomCalls"] as? Int, 0)
        XCTAssertEqual(beforeProbe["observerCalls"] as? Int, 0)

        _ = try await webView.callAsyncJavaScript(
            """
            const form = document.createElement('form');
            form.id = 'login';
            form.innerHTML = '<input id="u" autocomplete="username" style="width:120px;height:24px"><input id="p" type="password" style="width:120px;height:24px">';
            document.body.appendChild(form);
            return true;
            """,
            arguments: [:],
            in: nil,
            contentWorld: .page
        )

        let firstResult = try await inspect("#login", in: webView)
        let secondResult = try await inspect("#login", in: webView)
        let first = try XCTUnwrap(firstResult)
        let second = try XCTUnwrap(secondResult)
        let firstFormID = try XCTUnwrap(first["formID"] as? String)
        let secondFormID = try XCTUnwrap(second["formID"] as? String)
        let firstReadingID = try XCTUnwrap(first["readingID"] as? Int)
        let secondReadingID = try XCTUnwrap(second["readingID"] as? Int)
        XCTAssertEqual(firstFormID, secondFormID)
        XCTAssertEqual(secondReadingID, firstReadingID + 1)

        let afterInspect = try await webView.callAsyncJavaScript(
            "return { ...globalThis.__ohmProbe };",
            arguments: [:],
            in: nil,
            contentWorld: BrowserCredentialContentBridge.contentWorld
        )
        let afterInspectProbe = try XCTUnwrap(afterInspect as? [String: Any])
        XCTAssertEqual(afterInspectProbe["randomCalls"] as? Int, 2)
        XCTAssertEqual(afterInspectProbe["observerCalls"] as? Int, 0)

        let watched = try await webView.callAsyncJavaScript(
            """
            if (!globalThis.__ohmCredentialBridge?.offerPasswordStep()) return false;
            return globalThis.__ohmCredentialBridge?.holdKeys(formID, true, true) === true;
            """,
            arguments: ["formID": firstFormID],
            in: nil,
            contentWorld: BrowserCredentialContentBridge.contentWorld
        )
        XCTAssertEqual(watched as? Bool, true)

        let afterWatch = try await webView.callAsyncJavaScript(
            "return { ...globalThis.__ohmProbe };",
            arguments: [:],
            in: nil,
            contentWorld: BrowserCredentialContentBridge.contentWorld
        )
        let afterWatchProbe = try XCTUnwrap(afterWatch as? [String: Any])
        XCTAssertEqual(afterWatchProbe["observerCalls"] as? Int, 1)
    }

    func testIsolatedBridgeReadsAndFillsAnOrdinaryLoginForm() async throws {
        let webView = try await credentialBridgeWebView(
            html: """
                <!doctype html>
                <style>input { display: block; width: 220px; height: 32px; }</style>
                <form id="login">
                  <input id="login-user" autocomplete="username" value="person@example.com">
                  <input id="login-password" type="password" autocomplete="current-password" value="old-secret">
                  <input type="search" name="q">
                </form>
                """)

        let inspectionResult = try await inspect("#login", in: webView)
        let inspection = try XCTUnwrap(inspectionResult)
        let pageWorldBridgeVisibility = try await webView.callAsyncJavaScript(
            "return typeof globalThis.__ohmCredentialBridge;",
            arguments: [:],
            in: nil,
            contentWorld: .page
        )
        XCTAssertEqual(pageWorldBridgeVisibility as? String, "undefined")
        let fields = try XCTUnwrap(inspection["fields"] as? [[String: Any]])
        XCTAssertEqual(fields.compactMap { $0["type"] as? String }, ["text", "password"])
        XCTAssertEqual(fields.compactMap { $0["autocomplete"] as? String }, ["username", "current-password"])
        // A value the page put there is not one the person entered.
        XCTAssertEqual(fields.compactMap { $0["entered"] as? Bool }, [false, false])

        let formID = try XCTUnwrap(inspection["formID"] as? String)
        XCTAssertNotEqual(formID, "form-1")
        XCTAssertTrue(formID.hasPrefix("form-"))
        let readingID = try XCTUnwrap(inspection["readingID"] as? Int)
        let didFill = try await fill(
            formID: formID,
            readingID: readingID,
            entries: [["index": 0, "value": "filled@example.com"], ["index": 1, "value": "filled-secret"]],
            in: webView
        )
        XCTAssertTrue(didFill)
        let pageValues = try await pageJSON(
            """
            return JSON.stringify({
              username: document.querySelector('#login-user').value,
              password: document.querySelector('#login-password').value
            });
            """,
            in: webView
        )
        XCTAssertEqual(pageValues["username"] as? String, "filled@example.com")
        XCTAssertEqual(pageValues["password"] as? String, "filled-secret")
        let missingField = try await fill(
            formID: formID, readingID: readingID, entries: [["index": 7, "value": "x"]], in: webView)
        XCTAssertFalse(missingField)
        let staleReading = try await fill(
            formID: formID, readingID: readingID + 100, entries: [["index": 0, "value": "x"]], in: webView)
        XCTAssertFalse(staleReading)
    }

    func testReadingStopsAtFortyOwnedFieldsInDocumentOrder() async throws {
        let inside = (1...38).map { "<input id='field-\($0)'>" }.joined()
        let webView = try await credentialBridgeWebView(
            html: """
                <!doctype html>
                <input form="login" id="user" autocomplete="username">
                <form id="login"><input disabled><input type="search">\(inside)</form>
                <input form="login" id="secret" type="password">
                <input form="login" id="overflow">
                """)
        _ = try await webView.callAsyncJavaScript(
            """
            Object.defineProperty(document.querySelector("#overflow"), "form", {
              get() { throw new Error("Read beyond the field limit"); }
            });
            """, arguments: [:], in: nil, contentWorld: BrowserCredentialContentBridge.contentWorld)
        let reading = try await inspect("#login", in: webView)
        let fields = try XCTUnwrap(reading?["fields"] as? [[String: Any]])
        let expected = ["user"] + (1...38).map { "field-\($0)" } + ["secret"]
        XCTAssertEqual(fields.compactMap { $0["id"] as? String }, expected)
    }

    func testSignInStepDiscoversShadowControlsOnceAndSeesNewRootsOnNextCall() async throws {
        let webView = try await credentialBridgeWebView(html: "<!doctype html><main></main>")
        let before = try await signInStep(in: webView)
        XCTAssertEqual(before?["password"] as? Bool, false)
        let result = try await webView.callAsyncJavaScript(
            """
            const root = document.querySelector("main").attachShadow({ mode: "open" });
            root.innerHTML = '<input autocomplete="username"><input type="password"><button>Passkey</button>';
            const walk = document.createTreeWalker.bind(document);
            let walks = 0;
            document.createTreeWalker = (...args) => { walks++; return walk(...args); };
            const step = globalThis.__ohmCredentialBridge.signInStep();
            return { ...step, walks };
            """, arguments: [:], in: nil, contentWorld: BrowserCredentialContentBridge.contentWorld)
        let step = try XCTUnwrap(result as? [String: Any])
        XCTAssertEqual(step["walks"] as? Int, 1)
        for key in ["asks", "username", "password", "passkey"] {
            XCTAssertEqual(step[key] as? Bool, true, key)
        }
    }

    func testIsolatedBridgeRejectsOriginMismatchAndClearsOnPagehide() async throws {
        var received: [[String: Any]] = []
        let webView = try await credentialBridgeWebView(
            html: """
                <!doctype html>
                <style>input { display: block; width: 220px; height: 32px; }</style>
                <form id="login">
                  <input id="login-user" autocomplete="username" value="person@example.com">
                  <input id="login-password" type="password" autocomplete="current-password">
                </form>
                """,
            receive: { message in
                if let body = message.body as? [String: Any] {
                    received.append(body)
                }
            }
        )

        // Trigger offerPasswordStep so `offeredForm` is set for the form (matching live runtime focus/offer).
        let offered = try await webView.callAsyncJavaScript(
            "return globalThis.__ohmCredentialBridge?.offerPasswordStep() === true;",
            arguments: [:],
            in: nil,
            contentWorld: BrowserCredentialContentBridge.contentWorld
        )
        XCTAssertEqual(offered as? Bool, true)

        let focusMessage = try XCTUnwrap(received.last(where: { ($0["event"] as? String) == "focus" }))
        let formID = try XCTUnwrap(focusMessage["formID"] as? String)
        let readingID = try XCTUnwrap(focusMessage["readingID"] as? Int)

        // Wrong expectedOrigin is refused on both fill and valueOf.
        let wrongOriginFill = try await webView.callAsyncJavaScript(
            "return globalThis.__ohmCredentialBridge?.fill(formID, readingID, entries, false, expectedOrigin) === true;",
            arguments: [
                "formID": formID,
                "readingID": readingID,
                "entries": [["index": 1, "value": "phished-secret"]],
                "expectedOrigin": "https://attacker.example",
            ],
            in: nil,
            contentWorld: BrowserCredentialContentBridge.contentWorld
        )
        XCTAssertEqual(wrongOriginFill as? Bool, false)

        let wrongOriginValue = try await webView.callAsyncJavaScript(
            "return globalThis.__ohmCredentialBridge?.valueOf(formID, readingID, 0, expectedOrigin) ?? null;",
            arguments: [
                "formID": formID,
                "readingID": readingID,
                "expectedOrigin": "https://attacker.example",
            ],
            in: nil,
            contentWorld: BrowserCredentialContentBridge.contentWorld
        )
        XCTAssertTrue(wrongOriginValue == nil || wrongOriginValue is NSNull)

        // Matching origin reads value and fills normally.
        let rightOriginValue = try await webView.callAsyncJavaScript(
            "return globalThis.__ohmCredentialBridge?.valueOf(formID, readingID, 0, expectedOrigin) ?? null;",
            arguments: [
                "formID": formID,
                "readingID": readingID,
                "expectedOrigin": "https://forms.ohm.test",
            ],
            in: nil,
            contentWorld: BrowserCredentialContentBridge.contentWorld
        )
        XCTAssertEqual(rightOriginValue as? String, "person@example.com")

        // A synthetic untrusted pagehide event must not dismiss the offer or clear readings.
        _ = try await webView.callAsyncJavaScript(
            "window.dispatchEvent(new Event('pagehide')); return true;",
            arguments: [:],
            in: nil,
            contentWorld: .page
        )
        XCTAssertFalse(
            received.contains(where: { ($0["event"] as? String) == "key" && ($0["key"] as? String) == "dismiss" }))

        // Navigating away fires a trusted pagehide that dismisses the offer, and a stale fill fails.
        let waiter = CredentialBridgeNavigationWaiter(webView: webView)
        try await waiter.load(
            simulatedRequest: URLRequest(url: URL(string: "https://other.ohm.test/")!),
            responseHTML: "<!doctype html><html><body>navigated</body></html>"
        )
        let afterNavigationFill = try await webView.callAsyncJavaScript(
            "return globalThis.__ohmCredentialBridge?.fill(formID, readingID, entries, false, expectedOrigin) === true;",
            arguments: [
                "formID": formID,
                "readingID": readingID,
                "entries": [["index": 1, "value": "late-secret"]],
                "expectedOrigin": "https://forms.ohm.test",
            ],
            in: nil,
            contentWorld: BrowserCredentialContentBridge.contentWorld
        )
        XCTAssertEqual(afterNavigationFill as? Bool, false)
        XCTAssertTrue(
            received.contains(where: { ($0["event"] as? String) == "key" && ($0["key"] as? String) == "dismiss" }))
    }

    func testIsolatedBridgeDetectsHumanChallengesReadOnlyAndClearsOnceSolved() async throws {
        // Plain page reports no challenge.
        let clean = try await credentialBridgeWebView(
            html: "<!doctype html><html><head><title>Article</title></head><body><p>Hello</p></body></html>")
        let cleanChallenge = try await humanChallenge(in: clean)
        XCTAssertNil(cleanChallenge)

        // Cloudflare Turnstile interstitial is detected without any sign-in form.
        let turnstile = try await credentialBridgeWebView(
            html: """
                <!doctype html>
                <html>
                  <head>
                    <title>Just a moment...</title>
                    <script src="/cdn-cgi/challenge-platform/h/b/orchestrate/chl_page/v1"></script>
                  </head>
                  <body>
                    <div id="challenge-running" style="width: 300px; height: 80px;">Checking your browser</div>
                    <input type="hidden" name="cf-turnstile-response" value="">
                  </body>
                </html>
                """)
        let turnstileChallenge = try await humanChallenge(in: turnstile)
        XCTAssertEqual(turnstileChallenge?["kind"] as? String, "turnstile")
        let stepBefore = try await signInStep(in: turnstile)
        XCTAssertEqual(stepBefore?["check"] as? Bool, true)

        // Once the person passes the check and the response token is populated, detection clears to null.
        _ = try await turnstile.callAsyncJavaScript(
            "document.querySelector('[name=cf-turnstile-response]').value = 'solved-token'; return true;",
            arguments: [:],
            in: nil,
            contentWorld: .page
        )
        let turnstileAfter = try await humanChallenge(in: turnstile)
        XCTAssertNil(turnstileAfter)
        let stepAfter = try await signInStep(in: turnstile)
        XCTAssertEqual(stepAfter?["check"] as? Bool, false)

        // Visible reCAPTCHA challenge frame is reported and tiny/hidden frames are ignored.
        let recaptcha = try await credentialBridgeWebView(
            html: """
                <!doctype html>
                <html>
                  <body>
                    <iframe id="cap" src="https://www.google.com/recaptcha/api2/bframe?k=1"
                      style="width: 300px; height: 400px; border: 0;"></iframe>
                  </body>
                </html>
                """)
        let recaptchaChallenge = try await humanChallenge(in: recaptcha)
        XCTAssertEqual(recaptchaChallenge?["kind"] as? String, "recaptcha")
        _ = try await recaptcha.callAsyncJavaScript(
            "document.querySelector('#cap').style.display = 'none'; return true;",
            arguments: [:],
            in: nil,
            contentWorld: .page
        )
        let recaptchaAfter = try await humanChallenge(in: recaptcha)
        XCTAssertNil(recaptchaAfter)

        // Visible hCaptcha challenge frame is reported as hcaptcha.
        let hcaptcha = try await credentialBridgeWebView(
            html: """
                <!doctype html>
                <html>
                  <body>
                    <iframe src="https://newassets.hcaptcha.com/captcha/v1/abc/static/hcaptcha.html#frame=challenge"
                      style="width: 300px; height: 200px; border: 0;"></iframe>
                  </body>
                </html>
                """)
        let hcaptchaChallenge = try await humanChallenge(in: hcaptcha)
        XCTAssertEqual(hcaptchaChallenge?["kind"] as? String, "hcaptcha")
    }

    private func humanChallenge(in webView: WKWebView) async throws -> [String: Any]? {
        let value = try await webView.callAsyncJavaScript(
            "return JSON.stringify(globalThis.__ohmCredentialBridge?.humanChallenge() ?? null);",
            arguments: [:],
            in: nil,
            contentWorld: BrowserCredentialContentBridge.contentWorld
        )
        let json = try XCTUnwrap(value as? String)
        if json == "null" { return nil }
        let data = try XCTUnwrap(json.data(using: .utf8))
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func signInStep(in webView: WKWebView) async throws -> [String: Any]? {
        let value = try await webView.callAsyncJavaScript(
            "return JSON.stringify(globalThis.__ohmCredentialBridge?.signInStep() ?? null);",
            arguments: [:],
            in: nil,
            contentWorld: BrowserCredentialContentBridge.contentWorld
        )
        let json = try XCTUnwrap(value as? String)
        if json == "null" { return nil }
        let data = try XCTUnwrap(json.data(using: .utf8))
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func credentialBridgeWebView(
        html: String,
        receive: @escaping @MainActor (WKScriptMessage) -> Void = { _ in }
    ) async throws -> WKWebView {
        let configuration = WKWebViewConfiguration()
        _ = BrowserCredentialContentBridge.install(
            in: configuration.userContentController,
            receive: receive
        )
        let webView = WKWebView(frame: .init(x: 0, y: 0, width: 800, height: 600), configuration: configuration)
        let waiter = CredentialBridgeNavigationWaiter(webView: webView)
        try await waiter.load(
            simulatedRequest: URLRequest(url: URL(string: "https://forms.ohm.test/")!),
            responseHTML: html
        )
        return webView
    }

    private func inspect(_ selector: String, in webView: WKWebView) async throws -> [String: Any]? {
        let value = try await webView.callAsyncJavaScript(
            "return JSON.stringify(globalThis.__ohmCredentialBridge?.inspectForTesting(selector) ?? null);",
            arguments: ["selector": selector],
            in: nil,
            contentWorld: BrowserCredentialContentBridge.contentWorld
        )
        let json = try XCTUnwrap(value as? String)
        if json == "null" { return nil }
        let data = try XCTUnwrap(json.data(using: .utf8))
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func fill(
        formID: String,
        readingID: Int,
        entries: [[String: Any]],
        in webView: WKWebView
    ) async throws -> Bool {
        let value = try await webView.callAsyncJavaScript(
            "return globalThis.__ohmCredentialBridge?.fill(formID, readingID, entries, false) === true;",
            arguments: [
                "formID": formID,
                "readingID": readingID,
                "entries": entries,
            ],
            in: nil,
            contentWorld: BrowserCredentialContentBridge.contentWorld
        )
        return try XCTUnwrap(value as? Bool)
    }

    private func pageJSON(_ script: String, in webView: WKWebView) async throws -> [String: Any] {
        let value = try await webView.callAsyncJavaScript(
            script,
            arguments: [:],
            in: nil,
            contentWorld: .page
        )
        let json = try XCTUnwrap(value as? String)
        let data = try XCTUnwrap(json.data(using: .utf8))
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }
}

@MainActor
private final class CredentialBridgeNavigationWaiter: NSObject, WKNavigationDelegate {
    private weak var webView: WKWebView?
    private var continuation: CheckedContinuation<Void, any Error>?

    init(webView: WKWebView) {
        self.webView = webView
        super.init()
        webView.navigationDelegate = self
    }

    func load(simulatedRequest request: URLRequest, responseHTML: String) async throws {
        guard let webView else { throw CredentialBridgeNavigationWaiterError.releasedWebView }
        try await withCheckedThrowingContinuation { continuation in
            self.continuation = continuation
            webView.loadSimulatedRequest(request, responseHTML: responseHTML)
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation?) {
        continuation?.resume()
        continuation = nil
    }

    func webView(
        _ webView: WKWebView,
        didFail navigation: WKNavigation?,
        withError error: any Error
    ) {
        continuation?.resume(throwing: error)
        continuation = nil
    }

    func webView(
        _ webView: WKWebView,
        didFailProvisionalNavigation navigation: WKNavigation?,
        withError error: any Error
    ) {
        continuation?.resume(throwing: error)
        continuation = nil
    }
}

private enum CredentialBridgeNavigationWaiterError: Error {
    case releasedWebView
}
