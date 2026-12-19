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
}
