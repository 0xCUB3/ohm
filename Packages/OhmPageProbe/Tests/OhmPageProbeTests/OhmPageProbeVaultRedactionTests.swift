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
                source: ProbeScript.webAuthnIsolatedRelayScript(
                    handlerName: "ohmWebAuthn",
                    channelNonce: channelNonce
                ),
                injectionTime: .atDocumentStart,
                forMainFrameOnly: false,
                in: isolatedWorld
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
                  jsonId: cred.toJSON().id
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
    }
}
