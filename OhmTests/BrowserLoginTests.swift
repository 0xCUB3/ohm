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

        let parent = try XCTUnwrap(URL(string: "http://127.0.0.1:4001/login"))
        let frame = try XCTUnwrap(URL(string: "http://localhost:4002/frame"))
        let saved = try await browser.saveCredential(
            username: "ada@example.com", password: "secret-password", for: frame, in: space.id)

        // Login saved ONLY for the unrelated cross-site frame origin must not be listed on the parent page.
        let excluded = try await controller.loginOptions(
            forPage: parent, frames: [frame], asker: .ask, browser: browser)
        XCTAssertTrue(excluded.options.isEmpty)
        XCTAssertFalse(excluded.hasMatchingPasskey)

        // Login saved for both sites (or a same-site Apple subdomain) is listed with fields and no secret.
        let appleParent = try XCTUnwrap(URL(string: "https://appstoreconnect.apple.com/login"))
        let appleFrame = try XCTUnwrap(URL(string: "https://idmsa.apple.com/IDMSWebAuth/signin"))
        let apple = try await browser.saveCredential(
            username: "dev@apple.example", password: "apple-password", for: appleFrame, in: space.id)
        try await vault.saveExtras(BrowserCredentialExtras(notes: "", codeLink: Self.totpURI), for: apple)
        let listed = try await controller.loginOptions(
            forPage: appleParent, frames: [appleFrame], asker: .ask, browser: browser)
        XCTAssertEqual(listed.options.count, 1)
        XCTAssertEqual(listed.options.first?.id, apple.id)
        XCTAssertEqual(listed.options.first?.fields, ["username", "password", "code"])
        XCTAssertFalse(listed.hasMatchingPasskey)

        // Never-policy logins are omitted from the listing.
        controller.setOwnPolicy(.never, of: apple.id)
        let afterNever = try await controller.loginOptions(
            forPage: appleParent, frames: [appleFrame], asker: .ask, browser: browser)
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

        // 2. Single field fill by snapshot ref (used for Apple-style forms inside cross-origin iframes).
        try await loader.load(server.url("/iframe-form"))
        _ = try await webView.callAsyncJavaScript(
            ProbeScript.snapshotScript(generation: 1, interactiveOnly: true, showHidden: false, selector: nil),
            arguments: [:], in: nil, contentWorld: .page)
        let shown = try await evalJSON(
            ProbeScript.vaultFillFieldScript(
                ref: "e1", value: "secret-password", field: "password", expectedOrigin: origin), in: webView)
        XCTAssertEqual(shown["ok"] as? Bool, false, "A field that shows its text never gets a password")
        let refFill = try await evalJSON(
            ProbeScript.vaultFillFieldScript(
                ref: "e1", value: "ada@apple.example", field: "username", expectedOrigin: origin), in: webView)
        XCTAssertEqual(refFill["ok"] as? Bool, true)
        XCTAssertEqual(refFill["filled"] as? [String], ["username"])
        let typed = try await webView.evaluateJavaScript("document.querySelector('#apple-id').value") as? String
        XCTAssertEqual(typed, "ada@apple.example")

        // 3. Google-style passkey page with "Try another way" clickable via ordinary DOM interaction.
        try await loader.load(server.url("/google-pk"))
        let noFields = try await evalJSON(
            ProbeScript.vaultFillLoginScript(username: "ada@gmail.com", password: "pw", expectedOrigin: origin),
            in: webView)
        XCTAssertEqual(noFields["ok"] as? Bool, false)
        try await loader.wait {
            _ = try await self.webViewClick("Try another way", in: webView)
        }
        XCTAssertEqual(webView.url?.path, "/google-other")

        // 4. One-time code fill without echoing the code.
        try await loader.load(server.url("/totp"))
        let codeFill = try await evalJSON(
            ProbeScript.vaultFillTOTPScript(code: "123456", expectedOrigin: origin), in: webView)
        XCTAssertEqual(codeFill["ok"] as? Bool, true)
        XCTAssertEqual(codeFill["filled"] as? [String], ["totp"])
        XCTAssertFalse(String(describing: codeFill).contains("123456"))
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

private final class FixtureServer: @unchecked Sendable {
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
        listener.newConnectionHandler = { connection in Self.serve(connection, on: queue) }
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

    private static func serve(_ connection: NWConnection, on queue: DispatchQueue) {
        connection.start(queue: queue)
        connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { data, _, _, _ in
            let req = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
            let path = req.split(separator: " ").dropFirst().first.map(String.init) ?? "/"
            let body = Self.pages[path] ?? "<!doctype html><html><body>Done</body></html>"
            let res =
                "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
            connection.send(content: Data(res.utf8), completion: .contentProcessed { _ in connection.cancel() })
        }
    }

    private static let pages: [String: String] = [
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
        "/iframe-form": """
        <!doctype html><html><body><form action="/done">
        <input id="apple-id" type="email" autocomplete="username" style="width:200px;height:32px">
        <button type="submit">Continue</button></form></body></html>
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
