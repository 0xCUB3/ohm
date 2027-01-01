import Foundation
import Network
import OhmCore
import OhmPageProbe
import Synchronization
import WebKit
import XCTest

@testable import Ohm

/// Focused contract tests for `browser_login`: site/frame origin matching, blind fill scripts on localhost
/// (two-step login, cross-origin iframe, Google passkey + "Try another way", TOTP), Never filtering, and
/// person-vs-agent passkey attribution.
@MainActor
final class BrowserLoginTests: XCTestCase {
    private static let totpURI = "otpauth://totp/Ohm:ada%40example.com?secret=JBSWY3DPEHPK3PXP&issuer=Ohm"

    func testSameSiteAndFrameOriginMatchingRules() async throws {
        XCTAssertTrue(
            VaultOriginMatcher.isSameSite(
                try XCTUnwrap(URL(string: "https://appstoreconnect.apple.com/login")),
                try XCTUnwrap(URL(string: "https://idmsa.apple.com/IDMSWebAuth/signin"))))
        XCTAssertFalse(
            VaultOriginMatcher.isSameSite(
                try XCTUnwrap(URL(string: "https://appstoreconnect.apple.com/login")),
                try XCTUnwrap(URL(string: "https://evil.example/login"))))
        XCTAssertFalse(
            VaultOriginMatcher.isSameSite(
                try XCTUnwrap(URL(string: "http://127.0.0.1:4001/")),
                try XCTUnwrap(URL(string: "http://localhost:4002/"))))

        let vault = KeychainCredentialVault.inMemory()
        let space = SpaceState.Seed(name: "Work", tabs: [TabState.Seed.startPage()])
        let browser = BrowserStore.hostingPages(SessionState.Seed(spaces: [space]), credentialVault: vault)
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let controller = OhmAgentVaultController(isolated: true, defaults: defaults)
        controller.defaultPolicy = .always
        let client = VaultAsker.local(clientID: UUID(), hasFullAccess: true)

        let parent = try XCTUnwrap(URL(string: "http://127.0.0.1:4001/login"))
        let frame = try XCTUnwrap(URL(string: "http://localhost:4002/frame"))
        let saved = try await browser.saveCredential(
            username: "ada@example.com", password: "secret-password", for: frame, in: space.id)

        // Login saved ONLY for the unrelated cross-site frame origin must not be listed on the parent page.
        let excluded = try await controller.loginOptions(
            forPage: parent, frames: [frame], asker: client, browser: browser)
        XCTAssertTrue(excluded.options.isEmpty)
        XCTAssertFalse(excluded.hasMatchingPasskey)

        // Login saved for both sites (or a same-site Apple subdomain) is listed with fields and no secret.
        let appleParent = try XCTUnwrap(URL(string: "https://appstoreconnect.apple.com/login"))
        let appleFrame = try XCTUnwrap(URL(string: "https://idmsa.apple.com/IDMSWebAuth/signin"))
        let apple = try await browser.saveCredential(
            username: "dev@apple.example", password: "apple-password", for: appleFrame, in: space.id)
        try await vault.saveExtras(BrowserCredentialExtras(notes: "", codeLink: Self.totpURI), for: apple)
        let listed = try await controller.loginOptions(
            forPage: appleParent, frames: [appleFrame], asker: client, browser: browser)
        XCTAssertEqual(listed.options.count, 1)
        XCTAssertEqual(listed.options.first?.id, apple.id)
        XCTAssertEqual(listed.options.first?.fields, ["username", "password", "code"])
        XCTAssertFalse(listed.hasMatchingPasskey)

        // Never-policy logins are omitted from the listing.
        controller.setOwnPolicy(.never, of: apple.id)
        let afterNever = try await controller.loginOptions(
            forPage: appleParent, frames: [appleFrame], asker: client, browser: browser)
        XCTAssertTrue(afterNever.options.isEmpty)
        XCTAssertNotEqual(saved.id, apple.id)
    }

    func testLocalhostTwoStepIframePasskeyAndTOTPFlows() async throws {
        let server = try FixtureServer()
        defer { server.stop() }
        let webView = WKWebView(frame: .init(x: 0, y: 0, width: 800, height: 600))
        let loader = Loader(webView: webView)
        let origin = "http://127.0.0.1:\(server.port)"

        // 1. Username then password across two pages, submitted via vaultSubmitFormScript.
        try await loader.load(server.url("/step1"))
        let userFill = try await evalJSON(
            ProbeScript.vaultFillLoginScript(username: "ada@example.com", password: "pw", expectedOrigin: origin),
            in: webView)
        XCTAssertEqual(userFill["filled"] as? [String], ["username"])
        XCTAssertEqual(userFill["missed"] as? [String], ["password"])
        try await loader.wait {
            _ = try await self.evalJSON(ProbeScript.vaultSubmitFormScript(expectedOrigin: origin), in: webView)
        }
        XCTAssertEqual(webView.url?.path, "/step2")

        let pwFill = try await evalJSON(
            ProbeScript.vaultFillLoginScript(username: "ada@example.com", password: "pw", expectedOrigin: origin),
            in: webView)
        XCTAssertEqual(pwFill["filled"] as? [String], ["password"])
        XCTAssertEqual(pwFill["missed"] as? [String], ["username"])
        try await loader.wait {
            _ = try await self.evalJSON(ProbeScript.vaultSubmitFormScript(expectedOrigin: origin), in: webView)
        }
        XCTAssertEqual(webView.url?.path, "/done")

        // 2. Apple-style form: hidden/disabled password revealed after username submit without navigation,
        //    arrow icon button, "Continue with Password" chooser, and TOTP code page.
        try await loader.load(server.url("/apple"))
        let appleBefore = try await evalJSON(ProbeScript.vaultSignInStateScript(expectedOrigin: origin), in: webView)
        XCTAssertEqual(appleBefore["hasUsername"] as? Bool, true)
        XCTAssertEqual(appleBefore["hasPassword"] as? Bool, false)
        XCTAssertEqual(appleBefore["hasHiddenPassword"] as? Bool, true)
        let appleUser = try await evalJSON(
            ProbeScript.vaultFillLoginScript(username: "ada@apple.example", password: "pw", expectedOrigin: origin),
            in: webView)
        XCTAssertEqual(appleUser["filled"] as? [String], ["username"])
        let appleStep1Submit = try await evalJSON(
            ProbeScript.vaultSubmitFormScript(expectedOrigin: origin), in: webView)
        XCTAssertEqual(appleStep1Submit["submitted"] as? Bool, true)
        let appleMid = try await evalJSON(ProbeScript.vaultSignInStateScript(expectedOrigin: origin), in: webView)
        XCTAssertEqual(appleMid["hasContinueWithPassword"] as? Bool, true)
        let choiceClick = try await evalJSON(
            ProbeScript.vaultClickPasswordChoiceScript(expectedOrigin: origin), in: webView)
        XCTAssertEqual(choiceClick["clicked"] as? Bool, true)
        let applePwState = try await evalJSON(ProbeScript.vaultSignInStateScript(expectedOrigin: origin), in: webView)
        XCTAssertEqual(applePwState["hasPassword"] as? Bool, true)
        let applePw = try await evalJSON(
            ProbeScript.vaultFillLoginScript(username: "ada@apple.example", password: "pw", expectedOrigin: origin),
            in: webView)
        XCTAssertEqual(applePw["filled"] as? [String], ["password"])
        let appleStep2Submit = try await evalJSON(
            ProbeScript.vaultSubmitFormScript(expectedOrigin: origin), in: webView)
        XCTAssertEqual(appleStep2Submit["submitted"] as? Bool, true)
        let appleDone = try await evalJSON(ProbeScript.vaultSignInStateScript(expectedOrigin: origin), in: webView)
        XCTAssertEqual(appleDone["asksForDeviceCode"] as? Bool, true)

        // 3. Microsoft-style single page swapping fields in-place, shadow roots, same-origin iframe, and React input.
        for path in ["/microsoft", "/shadow", "/same-origin-iframe", "/react"] {
            try await loader.load(server.url(path))
            let first = try await evalJSON(
                ProbeScript.vaultFillLoginScript(
                    username: "ada@example.com", password: "pw-secret", expectedOrigin: origin), in: webView)
            XCTAssertEqual(first["ok"] as? Bool, true, path)
            _ = try await evalJSON(ProbeScript.vaultSubmitFormScript(expectedOrigin: origin), in: webView)
            let mid = try await evalJSON(ProbeScript.vaultSignInStateScript(expectedOrigin: origin), in: webView)
            if mid["hasPassword"] as? Bool == true {
                let second = try await evalJSON(
                    ProbeScript.vaultFillLoginScript(
                        username: "ada@example.com", password: "pw-secret", expectedOrigin: origin), in: webView)
                XCTAssertEqual(second["filled"] as? [String], ["password"], path)
                _ = try await evalJSON(ProbeScript.vaultSubmitFormScript(expectedOrigin: origin), in: webView)
            }
            let status = try await webView.evaluateJavaScript("document.body.dataset.status || ''") as? String
            XCTAssertEqual(status, "ok", path)
        }

        // 4. Invisible password fields and mismatched origins never receive a password.
        try await loader.load(server.url("/invisible"))
        let invisState = try await evalJSON(ProbeScript.vaultSignInStateScript(expectedOrigin: origin), in: webView)
        XCTAssertEqual(invisState["hasPassword"] as? Bool, false)
        XCTAssertEqual(invisState["hasHiddenPassword"] as? Bool, true)
        let invisFill = try await evalJSON(
            ProbeScript.vaultFillLoginScript(username: "ada@example.com", password: "pw", expectedOrigin: origin),
            in: webView)
        XCTAssertEqual(invisFill["ok"] as? Bool, false)
        let wrongOriginFill = try await evalJSON(
            ProbeScript.vaultFillLoginScript(
                username: "ada@example.com", password: "pw", expectedOrigin: "https://evil.example"), in: webView)
        XCTAssertEqual(wrongOriginFill["error"] as? String, "origin_mismatch")

        // 5. Wrong-password detection never echoes the password.
        try await loader.load(server.url("/rejected"))
        let rejState = try await evalJSON(ProbeScript.vaultSignInStateScript(expectedOrigin: origin), in: webView)
        XCTAssertEqual(rejState["isRejected"] as? Bool, true)
        XCTAssertTrue((rejState["error"] as? String ?? "").lowercased().contains("incorrect"))

        // 6. Google-style passkey page with "Try another way" clickable via ordinary DOM interaction.
        try await loader.load(server.url("/google-pk"))
        let noFields = try await evalJSON(
            ProbeScript.vaultFillLoginScript(username: "ada@gmail.com", password: "pw", expectedOrigin: origin),
            in: webView)
        XCTAssertEqual(noFields["ok"] as? Bool, false)
        try await loader.wait {
            _ = try await self.webViewClick("Try another way", in: webView)
        }
        XCTAssertEqual(webView.url?.path, "/google-other")

        // 7. One-time code fill without echoing the code.
        try await loader.load(server.url("/totp"))
        let codeFill = try await evalJSON(
            ProbeScript.vaultFillTOTPScript(code: "123456", expectedOrigin: origin), in: webView)
        XCTAssertEqual(codeFill["ok"] as? Bool, true)
        XCTAssertEqual(codeFill["filled"] as? [String], ["totp"])
        XCTAssertFalse(String(describing: codeFill).contains("123456"))
    }

    func testBridgeLoginFillMultiStepHostileAndRejected() async throws {
        let server = try FixtureServer()
        defer { server.stop() }
        let suite = "ohm.tests.login-fill.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let vault = OhmAgentVaultController(isolated: true, defaults: defaults)
        vault.defaultPolicy = .always
        let app = try BrowserMacApplication(vault: vault)
        let bridge = OhmOhmBrowserBridge(application: app)
        let space = try XCTUnwrap(app.browser.shownSpace)

        // Apple-style single-page multi-step (hidden pw + "Continue with Password" + device code) in ONE loginFill call.
        let appleURL = server.url("/apple")
        let appleCred = try await app.browser.saveCredential(
            username: "ada@apple.example", password: "pw", for: appleURL, in: space.id)
        let appleTab = try await bridge.openTab(url: appleURL, background: true)
        let appleReply = try await bridge.loginFill(tabID: appleTab.id, id: appleCred.id, allowed: true)
        guard case .filled(let filled, _, let sent, _, _, let note, let rejected) = appleReply else {
            return XCTFail("Expected filled response, got \(appleReply)")
        }
        XCTAssertEqual(filled, ["username", "password"])
        XCTAssertTrue(sent)
        XCTAssertFalse(rejected)
        XCTAssertTrue(note.lowercased().contains("device"), note)

        // Google-style two-page navigation + TOTP code in ONE loginFill call.
        let step1URL = server.url("/step1-totp")
        let googleCred = try await app.browser.saveCredential(
            username: "ada@example.com", password: "pw", for: step1URL, in: space.id)
        try await app.browser.credentialVault.saveExtras(
            BrowserCredentialExtras(notes: "", codeLink: Self.totpURI), for: googleCred)
        let googleTab = try await bridge.openTab(url: step1URL, background: true)
        let googleReply = try await bridge.loginFill(tabID: googleTab.id, id: googleCred.id, allowed: true)
        guard case .filled(let gFilled, _, let gSent, let gChanged, let gURL, _, let gRejected) = googleReply else {
            return XCTFail("Expected filled response, got \(googleReply)")
        }
        XCTAssertEqual(gFilled, ["username", "password", "totp"])
        XCTAssertTrue(gSent)
        XCTAssertTrue(gChanged)
        XCTAssertFalse(gRejected)
        XCTAssertTrue(URL(string: gURL)?.path == "/done", gURL)

        // Rejected password returns rejected=true and is NEVER tried again on a second call.
        let rejectURL = server.url("/reject-flow")
        let badCred = try await app.browser.saveCredential(
            username: "ada@example.com", password: "wrong", for: rejectURL, in: space.id)
        let rejectTab = try await bridge.openTab(url: rejectURL, background: true)
        let firstTry = try await bridge.loginFill(tabID: rejectTab.id, id: badCred.id, allowed: true)
        guard case .filled(let rFilled, _, _, _, _, let rNote, let rRejected) = firstTry else {
            return XCTFail("Expected rejected response, got \(firstTry)")
        }
        XCTAssertEqual(rFilled, ["username", "password"])
        XCTAssertTrue(rRejected)
        XCTAssertTrue(rNote.lowercased().contains("incorrect"), rNote)

        let secondTry = try await bridge.loginFill(tabID: rejectTab.id, id: badCred.id, allowed: true)
        guard case .filled(let r2Filled, _, _, _, _, _, let r2Rejected) = secondTry else {
            return XCTFail("Expected refused response, got \(secondTry)")
        }
        XCTAssertTrue(r2Filled.isEmpty, "Rejected password must never be filled again")
        XCTAssertTrue(r2Rejected)

        // Hostile parent (127.0.0.1) embedding a frame from localhost (credential saved ONLY for localhost): nothing filled.
        let otherHostURL = URL(string: "http://localhost:\(server.port)/step1")!
        let otherCred = try await app.browser.saveCredential(
            username: "ada@example.com", password: "pw", for: otherHostURL, in: space.id)
        let hostileTab = try await bridge.openTab(url: server.url("/hostile-parent"), background: true)
        let hostileReply = try await bridge.loginFill(tabID: hostileTab.id, id: otherCred.id, allowed: true)
        guard case .filled(let hFilled, _, let hSent, _, _, _, _) = hostileReply else {
            return XCTFail("Expected empty filled response, got \(hostileReply)")
        }
        XCTAssertTrue(hFilled.isEmpty)
        XCTAssertFalse(hSent)
    }

    func testPasskeyPersonInputCannotBeSpoofedByAgent() async throws {
        let space = SpaceState.Seed(name: "Work", tabs: [TabState.Seed.startPage()])
        let browser = BrowserStore.hostingPages(
            SessionState.Seed(spaces: [space]), credentialVault: KeychainCredentialVault.inMemory())
        let pool = BrowserPagePool(browser: browser)
        pool.present(tab: space.tabs[0].id, in: space.id)
        let page = try XCTUnwrap(pool.activePage)

        page.agentDocument = page.committedNavigationCount
        XCTAssertTrue(page.isUsedByAgent)

        // While an agent acts, notePersonInput must NOT clear agentDocument.
        let token = await page.credentialSession.beginAgentInput(evaluate: nil, inMainFrame: nil)
        page.notePersonInput()
        XCTAssertTrue(page.isUsedByAgent)
        await page.credentialSession.endAgentInput(token, evaluate: nil, inMainFrame: nil)

        // After the agent finishes, trusted person input restores person ownership.
        page.notePersonInput()
        XCTAssertFalse(page.isUsedByAgent)

        // Remote takeover session marks page as seen even without a visible local window.
        page.isWatchedRemotely = true
        XCTAssertTrue(page.isSeen)
        page.isWatchedRemotely = false
    }

    private func evalJSON(_ script: String, in webView: WKWebView) async throws -> [String: Any] {
        let raw = try await webView.callAsyncJavaScript(
            "return JSON.stringify(\(script));", arguments: [:], in: nil, contentWorld: .page)
        let json = try XCTUnwrap(raw as? String)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
    }

    private func webViewClick(_ label: String, in webView: WKWebView) async throws -> Any? {
        try await webView.callAsyncJavaScript(
            "for (const el of document.querySelectorAll('a,button')) if (el.textContent.trim() === label) { el.click(); return true; } return false;",
            arguments: ["label": label], in: nil, contentWorld: .page)
    }
}

/// Serves sign-in pages at 127.0.0.1, and at localhost as another site.
final class FixtureServer: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "ohm.login.fixture")
    let port: UInt16

    init() throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: .any)
        let listener = try NWListener(using: parameters)
        self.listener = listener
        let ready = DispatchSemaphore(value: 0)
        let boundPort = Mutex<UInt16>(0)
        listener.stateUpdateHandler = { [weak listener] state in
            if case .ready = state {
                let value = listener?.port?.rawValue ?? 0
                boundPort.withLock { $0 = value }
                ready.signal()
            } else if case .failed = state {
                ready.signal()
            }
        }
        let queue = self.queue
        listener.newConnectionHandler = { connection in
            Self.serve(connection, on: queue, port: boundPort.withLock { $0 })
        }
        listener.start(queue: queue)
        let waited = ready.wait(timeout: .now() + 5)
        let resolvedPort = boundPort.withLock { $0 }
        guard waited == .success, resolvedPort > 0 else {
            listener.cancel()
            throw NSError(domain: "FixtureServer", code: 1)
        }
        port = resolvedPort
    }

    func url(_ path: String) -> URL { URL(string: "http://127.0.0.1:\(port)\(path)")! }
    func stop() { listener.cancel() }

    private static func serve(_ connection: NWConnection, on queue: DispatchQueue, port: UInt16) {
        connection.start(queue: queue)
        connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { data, _, _, _ in
            let req = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
            let path = req.split(separator: " ").dropFirst().first.map(String.init) ?? "/"
            let body = (Self.pages[path] ?? "<!doctype html><html><body>Done</body></html>")
                .replacingOccurrences(of: "localhost:PORT", with: "localhost:\(port)")
            let res =
                "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
            connection.send(content: Data(res.utf8), completion: .contentProcessed { _ in connection.cancel() })
        }
    }

    private static let pages: [String: String] = [
        "/passkey-page": """
        <!doctype html><html><body>
        <iframe id="allowed" allow="publickey-credentials-get" src="http://localhost:PORT/passkey-frame"></iframe>
        <iframe id="kept-out" src="http://localhost:PORT/passkey-frame"></iframe>
        <script>
        const ask = (id, rpId) => new Promise((resolve) => {
          addEventListener('message', (event) => resolve(event.data), { once: true });
          const frame = document.getElementById(id);
          frame.focus();
          frame.contentWindow.postMessage(rpId, '*');
        });
        </script></body></html>
        """,
        "/passkey-frame": """
        <!doctype html><html><body><script>
        addEventListener('message', async (event) => {
          const answer = await navigator.credentials.get({ publicKey: { challenge: new Uint8Array(32), rpId: event.data } })
            .then((key) => new TextDecoder().decode(key.response.clientDataJSON), (error) => error.name);
          parent.postMessage(answer, '*');
        });
        </script></body></html>
        """,
        "/step1-totp": """
        <!doctype html><html><body><form action="/step2-totp" method="post">
        <input id="email" type="email" autocomplete="username" style="width:200px;height:32px">
        <button type="submit">Next</button></form></body></html>
        """,
        "/step2-totp": """
        <!doctype html><html><body><form action="/totp" method="post">
        <input id="pw" type="password" autocomplete="current-password" style="width:200px;height:32px">
        <button type="submit">Sign in</button></form></body></html>
        """,
        "/reject-flow": """
        <!doctype html><html><body><form id="f">
        <input id="u" type="email" autocomplete="username" style="width:200px;height:30px">
        <input id="p" type="password" autocomplete="current-password" style="width:200px;height:30px">
        <button type="submit">Sign in</button><div id="err" role="alert"></div></form>
        <script>document.getElementById('f').addEventListener('submit', (e) => {
          e.preventDefault();
          document.getElementById('err').textContent = 'Your password was incorrect. Please try again.';
        });</script></body></html>
        """,
        "/hostile-parent": """
        <!doctype html><html><body><h1>Hostile Parent</h1>
        <iframe src="http://localhost:PORT/step1" style="width:400px;height:200px"></iframe>
        </body></html>
        """,
        "/step1": """
        <!doctype html><html><body><form action="/step2" method="post">
        <input id="email" type="email" autocomplete="username" style="width:200px;height:32px">
        <button type="submit">Next</button></form></body></html>
        """,
        "/step2": """
        <!doctype html><html><body><form action="/done" method="post">
        <input id="pw" type="password" autocomplete="current-password" style="width:200px;height:32px">
        <button type="submit">Sign in</button></form></body></html>
        """,
        "/apple": """
        <!doctype html><html><body>
        <form onsubmit="return false">
          <div id="user-step">
            <input id="account" type="text" aria-label="Email or Phone Number" style="width:220px;height:32px">
            <button id="sign-in" type="button" aria-label="Continue" onclick="document.getElementById('user-step').hidden=true;document.getElementById('choice').hidden=false;">→</button>
          </div>
          <div id="choice" hidden>
            <p>Sign in with your passkey</p>
            <button type="button" onclick="document.getElementById('choice').hidden=true;const p=document.getElementById('pw');p.disabled=false;p.style.display='block';p.parentElement.style.display='block';">Continue with Password</button>
          </div>
          <div style="display:none">
            <input id="pw" type="password" disabled style="display:none;width:220px;height:32px">
            <button id="submit-pw" type="button" onclick="if(document.getElementById('pw').value==='pw'){document.body.innerHTML='<h1>Two-Factor Authentication</h1><p>Enter the verification code sent to your trusted device.</p>';}">Sign In</button>
          </div>
        </form></body></html>
        """,
        "/microsoft": """
        <!doctype html><html><body><div id="box">
        <input id="email" type="email" autocomplete="username" style="width:220px;height:32px">
        <button id="next" type="button" onclick="if(document.getElementById('email').value){document.getElementById('box').innerHTML='<input id=pw type=password style=width:220px;height:32px><button type=button onclick=&quot;if(document.getElementById(\\'pw\\').value===\\'pw-secret\\')document.body.dataset.status=\\'ok\\'&quot;>Sign in</button>';}">Next</button>
        </div></body></html>
        """,
        "/shadow": """
        <!doctype html><html><body><div id="host"></div><script>
        const root = document.getElementById('host').attachShadow({ mode: 'open' });
        root.innerHTML = '<form id="f"><input id="u" type="email" autocomplete="username" style="width:200px;height:30px"><input id="p" type="password" style="width:200px;height:30px"><button type="submit">Log in</button></form>';
        root.getElementById('f').addEventListener('submit', (e) => {
          e.preventDefault();
          if (root.getElementById('u').value === 'ada@example.com' && root.getElementById('p').value === 'pw-secret') document.body.dataset.status = 'ok';
        });
        </script></body></html>
        """,
        "/same-origin-iframe": """
        <!doctype html><html><body>
        <iframe id="bank" src="/bank-frame" style="width:400px;height:200px"></iframe>
        <script>window.addEventListener('message', (e) => { if (e.data === 'ok') document.body.dataset.status = 'ok'; });</script>
        </body></html>
        """,
        "/bank-frame": """
        <!doctype html><html><body><form id="f">
        <input id="u" type="text" name="username" style="width:200px;height:30px">
        <input id="p" type="password" style="width:200px;height:30px">
        <button type="submit">Sign In</button></form>
        <script>document.getElementById('f').addEventListener('submit', (e) => {
          e.preventDefault();
          if (document.getElementById('p').value === 'pw-secret') parent.postMessage('ok', location.origin);
        });</script></body></html>
        """,
        "/react": """
        <!doctype html><html><body><form id="f">
        <input id="u" type="email" autocomplete="username" style="width:200px;height:30px">
        <input id="p" type="password" autocomplete="current-password" style="width:200px;height:30px">
        <button type="submit">Sign In</button></form>
        <script>
        let state = { u: '', p: '' };
        const attach = (id, key) => {
          const el = document.getElementById(id);
          const desc = Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value');
          let last = el.value;
          Object.defineProperty(el, 'value', {
            get() { return desc.get.call(this); },
            set(v) { last = String(v); desc.set.call(this, v); }
          });
          el.addEventListener('input', () => {
            const cur = desc.get.call(el);
            if (cur !== last) { last = cur; state[key] = cur; }
          });
        };
        attach('u', 'u'); attach('p', 'p');
        document.getElementById('f').addEventListener('submit', (e) => {
          e.preventDefault();
          if (state.u === 'ada@example.com' && state.p === 'pw-secret') document.body.dataset.status = 'ok';
          else { document.getElementById('u').value = state.u; document.getElementById('p').value = state.p; }
        });
        </script></body></html>
        """,
        "/invisible": """
        <!doctype html><html><body>
        <div style="overflow:hidden;height:0"><input id="p1" type="password" style="width:200px;height:30px"></div>
        <input id="p2" type="password" style="opacity:0;width:200px;height:30px">
        <input id="p3" type="password" style="display:none;width:200px;height:30px">
        </body></html>
        """,
        "/rejected": """
        <!doctype html><html><body>
        <div role="alert">Your password was incorrect. Please try again.</div>
        <input type="password" style="width:200px;height:30px">
        </body></html>
        """,
        "/google-pk": """
        <!doctype html><html><body><h1>Use your passkey to confirm it's really you</h1>
        <button type="button">Continue</button>
        <a href="/google-other">Try another way</a></body></html>
        """,
        "/totp": """
        <!doctype html><html><body><form action="/done">
        <input id="otp" inputmode="numeric" autocomplete="one-time-code" style="width:200px;height:32px">
        <button type="submit">Verify</button></form></body></html>
        """,
    ]
}

@MainActor
private final class Loader: NSObject, WKNavigationDelegate {
    private weak var webView: WKWebView?
    private var continuation: CheckedContinuation<Void, any Error>?

    init(webView: WKWebView) {
        self.webView = webView
        super.init()
        webView.navigationDelegate = self
    }

    func load(_ url: URL) async throws {
        try await withCheckedThrowingContinuation { continuation in
            self.continuation = continuation
            webView?.load(URLRequest(url: url))
        }
    }

    func wait(_ trigger: @escaping @MainActor () async throws -> Void) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            self.continuation = continuation
            Task { @MainActor in
                do { try await trigger() } catch {
                    self.continuation?.resume(throwing: error)
                    self.continuation = nil
                }
            }
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        continuation?.resume()
        continuation = nil
    }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
        continuation?.resume(throwing: error)
        continuation = nil
    }
    func webView(
        _ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error
    ) {
        continuation?.resume(throwing: error)
        continuation = nil
    }
}
