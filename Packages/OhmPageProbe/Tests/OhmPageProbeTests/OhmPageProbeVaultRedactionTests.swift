import Foundation
import Testing
import WebKit

@testable import OhmPageProbe

@Suite("OhmPageProbe vault fill and password read-back redaction")
@MainActor
struct OhmPageProbeVaultRedactionTests {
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

    @Test("Vault fill marks sensitive fields and snapshots + redactedEvaluateScript never leak password or TOTP values")
    func vaultFillAndReadBackRedaction() async throws {
        let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 800, height: 600))
        let waiter = LoadWaiter()
        let html = """
            <!doctype html>
            <html>
              <body>
                <form id="login">
                  <label for="user">Username</label>
                  <input id="user" name="username" type="email" autocomplete="username" />
                  <label for="pw">Password</label>
                  <input id="pw" name="password" type="password" autocomplete="current-password" />
                  <label for="otp">Code</label>
                  <input id="otp" name="otp" type="text" autocomplete="one-time-code" />
                  <button type="submit">Sign In</button>
                </form>
              </body>
            </html>
            """
        await waiter.load(html, in: webView)

        let secretPassword = "SuperSecretVaultPassword!77"
        let secretTOTP = "739204"

        // 1. Blind login fill returns only field names, never the password.
        let fillRaw =
            try await webView.evaluateJavaScript(
                ProbeScript.vaultFillLoginScript(username: "alice@example.com", password: secretPassword)
            ) as? [String: Any]
        #expect(fillRaw?["ok"] as? Bool == true)
        #expect((fillRaw?["filled"] as? [String]) == ["username", "password"])

        // 2. Blind TOTP fill returns only ["totp"], never the code.
        let totpRaw =
            try await webView.evaluateJavaScript(
                ProbeScript.vaultFillTOTPScript(code: secretTOTP)
            ) as? [String: Any]
        #expect(totpRaw?["ok"] as? Bool == true)
        #expect((totpRaw?["filled"] as? [String]) == ["totp"])

        // 3. Snapshot redacts both password and freshly vault-filled OTP inputs.
        let snapRaw = try await webView.evaluateJavaScript(
            ProbeScript.snapshotScript(generation: 1, interactiveOnly: true, showHidden: false, selector: nil)
        )
        let snapJSON = try String(data: JSONSerialization.data(withJSONObject: snapRaw ?? [:]), encoding: .utf8) ?? ""
        #expect(!snapJSON.contains(secretPassword))
        #expect(!snapJSON.contains(secretTOTP))
        #expect(snapJSON.contains("[REDACTED]"))

        // 4. Attempting to read back password or vault-filled OTP via redactedEvaluateScript returns [REDACTED].
        let pwReadBack =
            try await webView.callAsyncJavaScript(
                "return await (\(ProbeScript.redactedEvaluateScript("document.querySelector('#pw').value")));",
                arguments: [:],
                in: nil,
                contentWorld: .page
            ) as? String
        #expect(pwReadBack == "[REDACTED]")

        let otpReadBack =
            try await webView.callAsyncJavaScript(
                "return await (\(ProbeScript.redactedEvaluateScript("document.querySelector('#otp').value")));",
                arguments: [:],
                in: nil,
                contentWorld: .page
            ) as? String
        #expect(otpReadBack == "[REDACTED]")

        let combinedReadBack =
            try await webView.callAsyncJavaScript(
                "return await (\(ProbeScript.redactedEvaluateScript("({ user: document.querySelector('#user').value, pw: document.querySelector('#pw').value, otp: document.querySelector('#otp').value })")));",
                arguments: [:],
                in: nil,
                contentWorld: .page
            ) as? String ?? ""
        #expect(combinedReadBack.contains("alice@example.com"))
        #expect(!combinedReadBack.contains(secretPassword))
        #expect(!combinedReadBack.contains(secretTOTP))
        #expect(combinedReadBack.contains("[REDACTED]"))
    }

    @Test("Vault fill scripts fail closed on origin mismatch and succeed on matching origin")
    func vaultFillExpectedOriginGuard() async throws {
        let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 800, height: 600))
        let waiter = LoadWaiter()
        let html = """
            <!doctype html>
            <html>
              <body>
                <form>
                  <input id="user" name="username" type="email" autocomplete="username" />
                  <input id="pw" name="password" type="password" autocomplete="current-password" />
                  <input id="otp" name="otp" type="text" autocomplete="one-time-code" />
                </form>
              </body>
            </html>
            """
        await waiter.load(html, in: webView)

        let wrongLogin =
            try await webView.evaluateJavaScript(
                ProbeScript.vaultFillLoginScript(
                    username: "alice@example.com",
                    password: "SecretPassword123",
                    expectedOrigin: "https://other.example"
                )
            ) as? [String: Any]
        #expect(wrongLogin?["ok"] as? Bool == false)
        #expect((wrongLogin?["filled"] as? [String])?.isEmpty == true)
        #expect(wrongLogin?["error"] as? String == "origin_mismatch")

        let wrongTOTP =
            try await webView.evaluateJavaScript(
                ProbeScript.vaultFillTOTPScript(
                    code: "123456",
                    expectedOrigin: "https://other.example"
                )
            ) as? [String: Any]
        #expect(wrongTOTP?["ok"] as? Bool == false)
        #expect((wrongTOTP?["filled"] as? [String])?.isEmpty == true)
        #expect(wrongTOTP?["error"] as? String == "origin_mismatch")

        let okLogin =
            try await webView.evaluateJavaScript(
                ProbeScript.vaultFillLoginScript(
                    username: "alice@example.com",
                    password: "SecretPassword123",
                    expectedOrigin: "https://example.com"
                )
            ) as? [String: Any]
        #expect(okLogin?["ok"] as? Bool == true)
        #expect((okLogin?["filled"] as? [String]) == ["username", "password"])

        let okTOTP =
            try await webView.evaluateJavaScript(
                ProbeScript.vaultFillTOTPScript(
                    code: "123456",
                    expectedOrigin: "https://example.com"
                )
            ) as? [String: Any]
        #expect(okTOTP?["ok"] as? Bool == true)
        #expect((okTOTP?["filled"] as? [String]) == ["totp"])
    }

    @Test(
        "redactedEvaluateScript scrubs split single-digit TOTP boxes, same-origin iframes, Map, Set, and typed arrays")
    func redactedEvaluateCoversSplitTOTPFramesAndCollections() async throws {
        let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 800, height: 600))
        let waiter = LoadWaiter()
        let html = """
            <!doctype html>
            <html>
              <body>
                <div id="otp-boxes">
                  <input maxlength="1" type="text" />
                  <input maxlength="1" type="text" />
                  <input maxlength="1" type="text" />
                  <input maxlength="1" type="text" />
                  <input maxlength="1" type="text" />
                  <input maxlength="1" type="text" />
                </div>
                <iframe id="frame" srcdoc="<input id='fpw' type='password' value='FrameSecret!99' />"></iframe>
              </body>
            </html>
            """
        await waiter.load(html, in: webView)

        let splitCode = "948271"
        let fill =
            try await webView.evaluateJavaScript(
                ProbeScript.vaultFillTOTPScript(code: splitCode, expectedOrigin: "https://example.com")
            ) as? [String: Any]
        #expect(fill?["ok"] as? Bool == true)

        let expr = """
            (() => {
              const digits = Array.from(document.querySelectorAll('#otp-boxes input')).map(i => i.value).join('');
              const framePw = document.querySelector('#frame').contentDocument.querySelector('#fpw').value;
              return {
                digits,
                framePw,
                map: new Map([['k', digits], [framePw, 'v']]),
                set: new Set([digits, framePw]),
                bytes: new TextEncoder().encode(framePw)
              };
            })()
            """
        let result =
            try await webView.callAsyncJavaScript(
                "return await (\(ProbeScript.redactedEvaluateScript(expr)));",
                arguments: [:],
                in: nil,
                contentWorld: .page
            ) as? String ?? ""
        #expect(!result.contains(splitCode))
        #expect(!result.contains("FrameSecret!99"))
        #expect(result.contains("[REDACTED]"))
        let domMarkerCount =
            try await webView.evaluateJavaScript(
                "document.querySelectorAll('[data-ohm-vault-filled], [data-ohm-sensitive]').length"
            ) as? Int
        #expect(domMarkerCount == 0)
    }

    @Test(
        "A one-time code goes only into a field the page has for one, whatever has focus",
        arguments: [
            (#"<input id="f" type="password" autocomplete="current-password">"#, false),
            (#"<input id="f" type="password" name="otp" maxlength="6">"#, false),
            (#"<input id="f" autocomplete="new-password" name="token">"#, false),
            (#"<input id="f">"#, false),
            (#"<input id="f" name="footprint">"#, false),
            (#"<label for="f">ZIP code</label><input id="f" inputmode="numeric">"#, false),
            (#"<label for="f">Country code</label><input id="f" type="tel">"#, false),
            (#"<input name="cardNumber"><label for="f">Security code</label><input id="f" type="tel">"#, false),
            (#"<input id="f" type="tel" name="phone" placeholder="Phone for verification">"#, false),
            (#"<input id="f" name="emailForVerification">"#, false),
            (#"<input id="f" autocomplete="one-time-code">"#, true),
            (#"<input id="f" type="password" autocomplete="one-time-code">"#, true),
            (#"<input id="f" type="password" autocomplete="current-password one-time">"#, false),
            (#"<input id="f" name="loginOtpInput">"#, true),
            (#"<label for="f">One-time password</label><input id="f">"#, true),
            (#"<span id="L">Enter the verification code</span><input id="f" aria-labelledby="L">"#, true),
            (#"<label for="f">Enter the code we sent to your phone</label><input id="f" inputmode="numeric">"#, true),
        ])
    func aCodeGoesOnlyWhereOneBelongs(_ field: String, takesCode: Bool) async throws {
        let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 800, height: 600))
        await LoadWaiter().load("<!doctype html><body>\(field)</body>", in: webView)
        let fill =
            try await webView.evaluateJavaScript(
                "document.getElementById('f').focus(); \(ProbeScript.vaultFillTOTPScript(code: "948271"))")
            as? [String: Any]
        #expect(fill?["ok"] as? Bool == takesCode)
        let value = try await webView.evaluateJavaScript("document.getElementById('f').value") as? String
        #expect(value == (takesCode ? "948271" : ""))
    }

    private final class RelayMessageHandler: NSObject, WKScriptMessageHandler {
        var onMessage: (@MainActor ([String: Any]) -> Void)?

        func userContentController(
            _ userContentController: WKUserContentController, didReceive message: WKScriptMessage
        ) {
            guard let dict = message.body as? [String: Any] else { return }
            MainActor.assumeIsolated {
                onMessage?(dict)
            }
        }
    }

    @Test(
        "Isolated-world WebAuthn relay bridges main-world navigator.credentials.get and preserves PublicKeyCredential prototypes"
    )
    func isolatedWorldWebAuthnRelayAndPrototypes() async throws {
        let isolatedWorld = WKContentWorld.world(name: "ohm.test.isolated.webauthn")
        let channelNonce = "testnonce1234567890abcdef"
        let config = WKWebViewConfiguration()
        let handler = RelayMessageHandler()
        config.userContentController.add(handler, contentWorld: isolatedWorld, name: "ohmWebAuthn")
        config.userContentController.addUserScript(
            WKUserScript(
                source: ProbeScript.webAuthnIsolatedRelayScript(channelNonce: channelNonce),
                injectionTime: .atDocumentStart,
                forMainFrameOnly: false,
                in: isolatedWorld
            )
        )
        config.userContentController.addUserScript(
            WKUserScript(
                source: ProbeScript.stealthMainWorldScript(channelNonce: channelNonce),
                injectionTime: .atDocumentStart,
                forMainFrameOnly: false,
                in: .page
            )
        )

        let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 800, height: 600), configuration: config)
        let waiter = LoadWaiter()
        await waiter.load("<!doctype html><html><body>WebAuthn Relay Test</body></html>", in: webView)

        // Inject the main-world override into `.page` world (matching Chromium's EvaluatePageScript path).
        _ = try await webView.callAsyncJavaScript(
            ProbeScript.webAuthnMainWorldRelayBridgeScript(channelNonce: channelNonce),
            arguments: [:],
            in: nil,
            contentWorld: .page
        )

        let expectedCredID = "Y3JlZC0xMjM0"
        var capturedMediation: String?
        var capturedRPID: String?

        handler.onMessage = { [weak webView] body in
            guard let requestID = body["requestId"] as? String else { return }
            capturedRPID = body["rpId"] as? String
            capturedMediation = body["mediation"] as? String
            let response: [String: Any]
            if capturedMediation == "conditional" {
                response = ["fallback": true]
            } else {
                response = [
                    "credentialID": expectedCredID,
                    "authenticatorData": "YXV0aGRhdGE",
                    "clientDataJSON": "eyJ0eXBlIjoid2ViYXV0aG4uZ2V0In0",
                    "signature": "c2lnbmF0dXJl",
                    "userHandle": "dXNlcg",
                ]
            }
            guard let payloadData = try? JSONSerialization.data(withJSONObject: response),
                let payloadJSON = String(data: payloadData, encoding: .utf8),
                let idData = try? JSONSerialization.data(withJSONObject: [requestID]),
                let idArr = String(data: idData, encoding: .utf8),
                idArr.count >= 2
            else { return }
            let idLit = String(idArr.dropFirst().dropLast())
            // Resolve through the isolated-world relay back into the main world.
            let relayJS = "globalThis.__ohmResolveWebAuthnRelay?.(\(idLit), \(payloadJSON));"
            Task { @MainActor in
                _ = try? await webView?.callAsyncJavaScript(
                    relayJS,
                    arguments: [:],
                    in: nil,
                    contentWorld: isolatedWorld
                )
            }
        }

        // Website code in `.page` world calls `navigator.credentials.get(...)`.
        let result =
            try await webView.callAsyncJavaScript(
                """
                const cred = await navigator.credentials.get({
                  publicKey: {
                    rpId: 'example.com',
                    challenge: new Uint8Array([1, 2, 3, 4])
                  }
                });
                return {
                  id: cred.id,
                  type: cred.type,
                  isPKC: typeof PublicKeyCredential !== 'undefined' ? (cred instanceof PublicKeyCredential) : true,
                  isAssertion: typeof AuthenticatorAssertionResponse !== 'undefined'
                    ? (cred.response instanceof AuthenticatorAssertionResponse)
                    : true,
                  sigBytes: cred.response.signature.byteLength,
                  jsonId: cred.toJSON().id,
                  messageHandlers: Object.keys(window.webkit?.messageHandlers ?? {}),
                  ohmGlobals: Object.getOwnPropertyNames(globalThis).filter((k) => k.includes('__ohm')),
                  ownCredGet: Object.getOwnPropertyDescriptor(navigator.credentials, 'get') !== undefined,
                  credGetName: navigator.credentials.get.name,
                  credGetSource: Function.prototype.toString.call(navigator.credentials.get),
                  pkcSource: Function.prototype.toString.call(PublicKeyCredential.isConditionalMediationAvailable)
                };
                """,
                arguments: [:],
                in: nil,
                contentWorld: .page
            ) as? [String: Any]

        #expect(capturedRPID == "example.com")
        #expect(capturedMediation == "optional")
        #expect(result?["id"] as? String == expectedCredID)
        #expect(result?["type"] as? String == "public-key")
        #expect(result?["isPKC"] as? Bool == true)
        #expect(result?["isAssertion"] as? Bool == true)
        #expect((result?["sigBytes"] as? Int ?? 0) > 0)
        #expect(result?["jsonId"] as? String == expectedCredID)
        #expect(result?["messageHandlers"] as? [String] == [])
        #expect(result?["ohmGlobals"] as? [String] == [])
        #expect(result?["ownCredGet"] as? Bool == false)
        #expect(result?["credGetName"] as? String == "get")
        #expect((result?["credGetSource"] as? String ?? "").contains("[native code]"))
        #expect((result?["pkcSource"] as? String ?? "").contains("[native code]"))
    }

    @Test(
        "Vault fill scripts refuse to fill when unforgeable window.__ohmCustomScriptRan is set, even if globalThis is overwritten"
    )
    func vaultFillRefusesAfterCustomScriptMarkerAndGlobalThisTampering() async throws {
        let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 800, height: 600))
        let waiter = LoadWaiter()
        let html = """
            <!doctype html>
            <html><body>
              <input id="pw" type="password" autocomplete="current-password" />
              <input id="otp" type="text" autocomplete="one-time-code" />
            </body></html>
            """
        await waiter.load(html, in: webView)

        _ = try await webView.evaluateJavaScript(
            """
            Object.defineProperty(window, '__ohmCustomScriptRan', { value: true, writable: false, configurable: false });
            try { globalThis.globalThis = {}; } catch (_) {}
            true
            """)

        let loginRes =
            try await webView.evaluateJavaScript(
                ProbeScript.vaultFillLoginScript(
                    username: "alice@example.com", password: "Secret!99", expectedOrigin: "https://example.com")
            ) as? [String: Any]
        #expect(loginRes?["ok"] as? Bool == false)
        #expect(loginRes?["error"] as? String == "custom_script_ran")

        let totpRes =
            try await webView.evaluateJavaScript(
                ProbeScript.vaultFillTOTPScript(code: "123456", expectedOrigin: "https://example.com")
            ) as? [String: Any]
        #expect(totpRes?["ok"] as? Bool == false)
        #expect(totpRes?["error"] as? String == "custom_script_ran")

        let pwVal = try await webView.evaluateJavaScript("document.querySelector('#pw').value") as? String
        let otpVal = try await webView.evaluateJavaScript("document.querySelector('#otp').value") as? String
        #expect(pwVal == "")
        #expect(otpVal == "")
    }
}
