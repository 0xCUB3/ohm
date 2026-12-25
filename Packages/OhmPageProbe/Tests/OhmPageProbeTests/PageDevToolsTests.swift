import Foundation
import OhmCore
import Testing
import WebKit

@testable import OhmPageProbe

@Suite("PageDevToolsScript")
struct PageDevToolsTests {
    @MainActor
    private final class TestWebView: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        let webView: WKWebView
        var messages: [[String: Any]] = []
        private var loadContinuation: CheckedContinuation<Void, Never>?
        private var isLoaded = false

        init(handlerName: String? = nil) {
            let config = WKWebViewConfiguration()
            webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 1024, height: 768), configuration: config)
            super.init()
            webView.navigationDelegate = self
            if let handlerName {
                config.userContentController.add(self, name: handlerName)
            }
        }

        func load(_ html: String, baseURL: URL = URL(string: "http://localhost:3000/")!) async {
            isLoaded = false
            webView.loadHTMLString(html, baseURL: baseURL)
            await withCheckedContinuation { continuation in
                if isLoaded {
                    continuation.resume()
                } else {
                    loadContinuation = continuation
                }
            }
        }

        func eval(_ script: String, world: WKContentWorld = .page) async throws -> Any? {
            try await webView.callAsyncJavaScript(
                "return await (\(script));", arguments: [:], in: nil, contentWorld: world)
        }

        func exec(_ script: String, world: WKContentWorld = .page) async throws -> Any? {
            try await webView.callAsyncJavaScript(script, arguments: [:], in: nil, contentWorld: world)
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            isLoaded = true
            loadContinuation?.resume()
            loadContinuation = nil
        }

        func userContentController(
            _ userContentController: WKUserContentController, didReceive message: WKScriptMessage
        ) {
            if let dict = message.body as? [String: Any] {
                messages.append(dict)
            }
        }
    }

    @Test("Loopback dev origin check is strictly narrow")
    func loopbackOriginCheck() {
        #expect(PageDevToolsScript.isLoopbackDevOrigin(URL(string: "http://localhost:3000/app")))
        #expect(PageDevToolsScript.isLoopbackDevOrigin(URL(string: "https://localhost/")))
        #expect(PageDevToolsScript.isLoopbackDevOrigin(URL(string: "http://127.0.0.1:5173")))
        #expect(PageDevToolsScript.isLoopbackDevOrigin(URL(string: "http://127.0.1.5:8080")))
        #expect(PageDevToolsScript.isLoopbackDevOrigin(URL(string: "http://[::1]:3000")))
        #expect(PageDevToolsScript.isLoopbackDevOrigin(URL(string: "http://my-app.localhost:4000")))

        #expect(!PageDevToolsScript.isLoopbackDevOrigin(URL(string: "http://192.168.1.10:3000")))
        #expect(!PageDevToolsScript.isLoopbackDevOrigin(URL(string: "http://10.0.0.5:3000")))
        #expect(!PageDevToolsScript.isLoopbackDevOrigin(URL(string: "https://example.com")))
        #expect(!PageDevToolsScript.isLoopbackDevOrigin(URL(string: "file:///tmp/index.html")))
        #expect(!PageDevToolsScript.isLoopbackDevOrigin(URL(string: "http://localhost.example.com")))
        #expect(!PageDevToolsScript.isLoopbackDevOrigin(nil))
    }

    @Test("Source path normalization and workspace boundary check")
    func sourcePathSafety() {
        #expect(PageDevToolsScript.normalizeSourcePath("webpack-internal:///./src/App.tsx?v=123") == "src/App.tsx")
        #expect(PageDevToolsScript.normalizeSourcePath("http://localhost:3000/src/Button.tsx?t=9") == "/src/Button.tsx")
        #expect(PageDevToolsScript.normalizeSourcePath("javascript:alert(1)") == nil)
        #expect(PageDevToolsScript.normalizeSourcePath("src/bad\0.tsx") == nil)

        let root = "/tmp/ohm-ws-test"
        #expect(PageDevToolsScript.resolveWorkspacePath("src/App.tsx", workspaceRoot: root) == "src/App.tsx")
        #expect(PageDevToolsScript.resolveWorkspacePath("../etc/passwd", workspaceRoot: root) == nil)
        #expect(PageDevToolsScript.resolveWorkspacePath("/etc/passwd", workspaceRoot: root) == nil)
    }

    @Test("Hydration error detection matches React, Next, Vue, Svelte patterns")
    func hydrationDetection() {
        #expect(PageDevToolsScript.isHydrationError("Hydration failed because the server rendered HTML didn't match"))
        #expect(PageDevToolsScript.isHydrationError("Warning: Text content did not match. Server: 'A' Client: 'B'"))
        #expect(PageDevToolsScript.isHydrationError("Hydration completed but contains mismatches."))
        #expect(PageDevToolsScript.isHydrationError("Minified React error #418"))
        #expect(!PageDevToolsScript.isHydrationError("Cannot read properties of undefined"))
    }

    @Test("React 18, React 19, Vue, and Svelte source extraction with owner stack")
    @MainActor
    func frameworkComponentExtraction() async throws {
        let host = TestWebView()
        let html = """
            <!doctype html>
            <html><body>
              <div id="r18"><button id="r18btn">Save</button></div>
              <div id="r19"><button id="r19btn">Submit</button></div>
              <div id="vue"><span id="vuespan">Vue</span></div>
              <div id="svelte"><p id="sveltep">Svelte</p></div>
              <script>
                // React 18 fiber with _debugSource + _debugOwner chain
                const r18Btn = document.getElementById('r18btn');
                const r18App = { type: { name: 'App' }, _debugSource: { fileName: '/repo/src/App.tsx', lineNumber: 5, columnNumber: 3 }, _debugOwner: null };
                const r18Card = { type: { displayName: 'CheckoutCard' }, _debugSource: { fileName: '/repo/src/CheckoutCard.tsx', lineNumber: 22, columnNumber: 7 }, _debugOwner: r18App };
                r18Btn.__reactFiber$abc = { type: { name: 'PrimaryButton' }, _debugSource: { fileName: '/repo/src/Button.tsx', lineNumber: 14, columnNumber: 9 }, _debugOwner: r18Card };

                // React 19 fiber with _debugStack string
                const r19Btn = document.getElementById('r19btn');
                const r19Parent = {
                  type: { name: 'HeroSection' },
                  _debugStack: 'Error\\n    at HeroSection (http://localhost:3000/src/Hero.tsx:10:4)',
                  _debugOwner: null
                };
                r19Btn.__reactFiber$xyz = {
                  type: { name: 'CtaButton' },
                  _debugStack: { stack: 'Error\\nCtaButton@http://localhost:3000/src/Cta.tsx:31:12' },
                  _debugOwner: r19Parent
                };

                // Vue 3 component instance chain
                const vueSpan = document.getElementById('vuespan');
                vueSpan.__vueParentComponent = {
                  type: { __name: 'NavBadge', __file: 'src/components/NavBadge.vue' },
                  parent: { type: { name: 'HeaderBar', __file: 'src/components/HeaderBar.vue' }, parent: null }
                };

                // Svelte meta loc
                const svelteP = document.getElementById('sveltep');
                svelteP.__svelte_meta = { loc: { file: 'src/routes/Home.svelte', line: 41, char: 2 } };
              </script>
            </body></html>
            """
        await host.load(html)

        // React 18
        let r18Raw = try await host.eval(PageDevToolsScript.inspectElementScript(selector: "#r18btn"))
        let r18 = try #require(PageDevToolsScript.parseInspection(from: r18Raw))
        #expect(r18.found)
        #expect(r18.framework == "react")
        #expect(r18.componentName == "PrimaryButton")
        #expect(r18.source?.file == "/repo/src/Button.tsx")
        #expect(r18.source?.line == 14)
        #expect(r18.source?.column == 9)
        #expect(r18.ownerStack.map(\.name) == ["PrimaryButton", "CheckoutCard", "App"])

        // React 19
        let r19Raw = try await host.eval(PageDevToolsScript.inspectElementScript(selector: "#r19btn"))
        let r19 = try #require(PageDevToolsScript.parseInspection(from: r19Raw))
        #expect(r19.found)
        #expect(r19.framework == "react")
        #expect(r19.componentName == "CtaButton")
        #expect(r19.source?.file == "/src/Cta.tsx")
        #expect(r19.source?.line == 31)
        #expect(r19.source?.column == 12)
        #expect(r19.sourceMapURL == "http://localhost:3000/src/Cta.tsx.map")
        #expect(r19.ownerStack.map(\.name) == ["CtaButton", "HeroSection"])

        // Vue
        let vueRaw = try await host.eval(PageDevToolsScript.inspectElementScript(selector: "#vuespan"))
        let vue = try #require(PageDevToolsScript.parseInspection(from: vueRaw))
        #expect(vue.found)
        #expect(vue.framework == "vue")
        #expect(vue.componentName == "NavBadge")
        #expect(vue.source?.file == "src/components/NavBadge.vue")
        #expect(vue.ownerStack.map(\.name) == ["NavBadge", "HeaderBar"])

        // Svelte
        let svRaw = try await host.eval(PageDevToolsScript.inspectElementScript(selector: "#sveltep"))
        let sv = try #require(PageDevToolsScript.parseInspection(from: svRaw))
        #expect(sv.found)
        #expect(sv.framework == "svelte")
        #expect(sv.componentName == "Home")
        #expect(sv.source?.file == "src/routes/Home.svelte")
        #expect(sv.source?.line == 42)
        #expect(sv.source?.column == 3)
    }

    @Test("WCAG contrast calculation and secret/password HTML redaction")
    @MainActor
    func contrastAndRedaction() async throws {
        let host = TestWebView()
        let html = """
            <!doctype html>
            <html><body style="background:#ffffff;">
              <div style="background:rgba(0,0,0,1);">
                <p id="high" style="color:rgb(255,255,255); font-size:16px;">Hello</p>
                <p id="low" style="color:rgb(60,60,60); font-size:14px;">Dim</p>
              </div>
              <form>
                <input id="pw" type="password" value="hunter2-secret-value" data-api-key="sk-proj-1234567890abcdefghij1234">
                <span id="vault" data-ohm-vault-filled="true">TopSecretToken</span>
              </form>
            </body></html>
            """
        await host.load(html)

        let high = try #require(
            PageDevToolsScript.parseInspection(
                from: try await host.eval(PageDevToolsScript.inspectElementScript(selector: "#high"))))
        #expect((high.contrast?.ratio ?? 0) >= 20.0)
        #expect(high.contrast?.aa == true)
        #expect(high.contrast?.aaa == true)

        let low = try #require(
            PageDevToolsScript.parseInspection(
                from: try await host.eval(PageDevToolsScript.inspectElementScript(selector: "#low"))))
        #expect((low.contrast?.ratio ?? 99) < 3.0)
        #expect(low.contrast?.aa == false)

        let pw = try #require(
            PageDevToolsScript.parseInspection(
                from: try await host.eval(PageDevToolsScript.inspectElementScript(selector: "#pw")),
                knownSecrets: ["hunter2-secret-value"]))
        #expect(pw.isPasswordOrVaultMasked)
        #expect(!(pw.outerHTML ?? "").contains("hunter2-secret-value"))
        #expect(!(pw.outerHTML ?? "").contains("sk-proj-"))
        #expect((pw.outerHTML ?? "").contains("[REDACTED]"))

        let vault = try #require(
            PageDevToolsScript.parseInspection(
                from: try await host.eval(PageDevToolsScript.inspectElementScript(selector: "#vault"))))
        #expect(vault.isPasswordOrVaultMasked)
        #expect(!(vault.outerHTML ?? "").contains("TopSecretToken"))
    }

    @Test("Dev telemetry captures console/hydration/fetch/XHR with redaction and tears down cleanly")
    @MainActor
    func devTelemetryAndCleanTeardown() async throws {
        let host = TestWebView(handlerName: PageDevToolsScript.loopbackHandlerName)
        await host.load("<!doctype html><html><body><input type='password' value='my-pw-987654'></body></html>")

        _ = try await host.exec(
            "window.__origLog = console.log; window.__origFetch = window.fetch; window.__origXHROpen = XMLHttpRequest.prototype.open; return true;"
        )

        // Install telemetry
        let installed = try await host.eval(PageDevToolsScript.devTelemetryScript()) as? Bool
        #expect(installed == true)

        // Verify double-install is a no-op
        let reinstall = try await host.eval(PageDevToolsScript.devTelemetryScript()) as? Bool
        #expect(reinstall == false)

        // Emit console messages (including secret and hydration error)
        _ = try await host.exec(
            """
            console.log('hello bearer Bearer eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxIn0.abc123456789');
            console.error('Hydration failed because the server rendered HTML didn\\'t match');
            console.warn('leak my-pw-987654 key=sk-proj-1234567890abcdefghij1234');
            try { await fetch('http://localhost:1/api/items?token=supersecret123&ok=1', { method: 'POST' }); } catch (_) {}
            try {
              await new Promise((resolve) => {
                const xhr = new XMLHttpRequest();
                xhr.open('DELETE', 'http://localhost:1/api/item/9?api_key=abc123secret');
                xhr.addEventListener('loadend', resolve);
                xhr.send();
              });
            } catch (_) {}
            return true;
            """)

        // Verify non-loopback script refuses to install
        let nonLoopback = TestWebView(handlerName: PageDevToolsScript.loopbackHandlerName)
        await nonLoopback.load(
            "<!doctype html><html><body></body></html>", baseURL: URL(string: "https://example.com/")!)
        let refused = try await nonLoopback.eval(PageDevToolsScript.devTelemetryScript()) as? Bool
        #expect(refused == false)

        try await Task.sleep(for: .milliseconds(100))

        let consoleMessages = host.messages.filter { ($0["kind"] as? String) == "console" }
        #expect(consoleMessages.count >= 3)
        let logText = consoleMessages.compactMap { $0["text"] as? String }.joined(separator: "\n")
        #expect(!logText.contains("eyJhbGciOiJIUzI1NiJ9"))
        #expect(!logText.contains("my-pw-987654"))
        #expect(!logText.contains("sk-proj-1234567890"))
        #expect(consoleMessages.contains { ($0["isHydrationError"] as? Bool) == true })

        let networkMessages = host.messages.filter { ($0["kind"] as? String) == "network" }
        #expect(networkMessages.contains { ($0["method"] as? String) == "POST" && ($0["type"] as? String) == "fetch" })
        #expect(
            networkMessages.contains {
                ($0["method"] as? String) == "DELETE" && ($0["type"] as? String) == "xmlhttprequest"
            })
        let netText = networkMessages.compactMap { $0["url"] as? String }.joined(separator: "\n")
        #expect(!netText.contains("supersecret123"))
        #expect(!netText.contains("abc123secret"))
        #expect(netText.contains("[REDACTED]"))

        // Test teardown restores EXACT original functions
        let tornDown = try await host.eval(PageDevToolsScript.devTelemetryTeardownScript()) as? Bool
        #expect(tornDown == true)
        let restored =
            try await host.eval(
                "console.log === window.__origLog && window.fetch === window.__origFetch && XMLHttpRequest.prototype.open === window.__origXHROpen"
            ) as? Bool
        #expect(restored == true)

        // Calling teardown again returns false (cleanly removed)
        let secondTeardown = try await host.eval(PageDevToolsScript.devTelemetryTeardownScript()) as? Bool
        #expect(secondTeardown == false)
    }

    // MARK: - Element picker

    private static let pickerPage = """
        <!doctype html>
        <html><body style="margin:0">
          <div id="outer" style="position:absolute;left:100px;top:100px;width:200px;height:120px">
            <button id="buy" class="primary" disabled
              style="all:unset;position:absolute;left:0;top:0;width:12px;height:12px"></button>
          </div>
          <iframe id="frame" style="position:absolute;left:400px;top:100px;width:80px;height:80px;border:0"></iframe>
          <script>
            window.seen = [];
            for (const type of ['pointerdown', 'mousedown', 'mouseup', 'click', 'keydown', 'contextmenu']) {
              document.addEventListener(type, () => seen.push(type), true);
            }
            window.send = (type, x, y, more = {}) => (document.elementFromPoint(x, y) || document.body).dispatchEvent(
              new (type === 'keydown' ? KeyboardEvent : MouseEvent)(
                type, { bubbles: true, cancelable: true, composed: true, clientX: x, clientY: y, ...more }));
            window.isClean = () => !document.getElementById('ohm-dev-picker-host')
              && !globalThis[Symbol.for('ohm.devPickerController')];
          </script>
        </body></html>
        """

    /// Starts the picker, runs `events` once it is up, and answers what the person picked.
    @MainActor
    private func pick(in host: TestWebView, _ events: String) async throws -> PageDevToolsPick? {
        let raw = try await host.exec(
            "const answer = \(PageDevToolsScript.pickElementScript()); \(events); return await answer;")
        return PageDevToolsScript.parsePick(from: raw)
    }

    @Test("A click picks what is under it, whatever its size or state, and the page neither sees it nor keeps a trace")
    @MainActor
    func pickerPicksCleanly() async throws {
        let host = TestWebView()
        await host.load(Self.pickerPage)

        let button = try #require(try await pick(in: host, "send('mousedown', 104, 104); send('click', 104, 104)"))
        #expect(button.status == .picked && !button.continuePicking)
        #expect(button.inspection?.id == "buy")
        #expect(button.inspection?.bounds?.width == 12)
        #expect(button.crop == PageDevToolsBounds(x: 92, y: 92, width: 28, height: 28))

        let frame = try #require(try await pick(in: host, "send('click', 420, 120)"))
        #expect(frame.inspection?.tag == "iframe")

        #expect(try await host.eval("isClean() && seen.length === 0") as? Bool == true)
        _ = try await host.exec("send('click', 104, 160); return true;")
        #expect(try await host.eval("seen.join()") as? String == "click")
    }

    @Test("Shift-clicks answer in order and keep the picker until a plain click")
    @MainActor
    func pickerKeepsPicking() async throws {
        let host = TestWebView()
        await host.load(Self.pickerPage)

        let first = try #require(
            try await pick(in: host, "send('click', 104, 104, { shiftKey: true }); send('click', 250, 200)"))
        #expect(first.inspection?.id == "buy" && first.continuePicking)
        let second = try #require(try await pick(in: host, ""))
        #expect(second.inspection?.id == "outer" && !second.continuePicking)
        #expect(try await host.eval("isClean()") as? Bool == true)
    }

    @Test("Arrow keys walk to the parent and back, and Escape, a right-click or Ohm ends the picker without a trace")
    @MainActor
    func pickerKeysAndCancel() async throws {
        let host = TestWebView()
        await host.load(Self.pickerPage)
        let press = "for (const key of keys) send('keydown', 104, 104, { key });"

        let parent = try await pick(
            in: host, "send('pointermove', 104, 104); const keys = ['ArrowUp', 'Enter']; \(press)")
        #expect(parent?.inspection?.id == "outer")
        let child = try await pick(
            in: host, "send('pointermove', 104, 104); const keys = ['[', '[', ']', ']', 'Enter']; \(press)")
        #expect(child?.inspection?.id == "buy")

        let kept = try await pick(
            in: host, "send('click', 104, 104, { shiftKey: true }); const keys = ['Escape']; \(press)")
        #expect(kept?.inspection?.id == "buy")
        #expect(try await pick(in: host, "")?.status == .cancelled)
        #expect(try await pick(in: host, "send('contextmenu', 104, 104)")?.status == .cancelled)
        #expect(try await pick(in: host, PageDevToolsScript.cancelPickingScript())?.status == .cancelled)
        #expect(try await host.eval("isClean() && seen.length === 0") as? Bool == true)
        #expect(try await host.eval(PageDevToolsScript.cancelPickingScript()) as? Bool == false)
    }

    @Test("A point answers its element, and a password anywhere on the page keeps every picture back")
    @MainActor
    func pickAtPoint() async throws {
        let host = TestWebView()
        await host.load(Self.pickerPage)
        let script = PageDevToolsScript.pickElementScript(atX: 250, y: 200)

        let open = try #require(PageDevToolsScript.parsePick(from: try await host.eval(script)))
        #expect(open.inspection?.id == "outer" && open.crop != nil)
        _ = try await host.exec(
            "document.body.insertAdjacentHTML('beforeend', '<input type=password value=hunter2>'); return true;")
        let guarded = try #require(PageDevToolsScript.parsePick(from: try await host.eval(script)))
        #expect(guarded.inspection?.id == "outer" && guarded.crop == nil)
        #expect(try await host.eval("isClean()") as? Bool == true)
    }

    @Test("A highlight finds its element, goes by itself, and says when the element is gone")
    @MainActor
    func highlight() async throws {
        let host = TestWebView()
        await host.load(Self.pickerPage)
        let isShown = "Boolean(document.getElementById('ohm-dev-highlight-host'))"

        #expect(try await host.eval(PageDevToolsScript.highlightElementScript(selector: "#gone")) as? Bool == false)
        #expect(try await host.eval(PageDevToolsScript.highlightElementScript(selector: "#outer")) as? Bool == true)
        #expect(try await host.eval(isShown) as? Bool == true)
        for _ in 0..<40 where try await host.eval(isShown) as? Bool == true {
            try await Task.sleep(for: .milliseconds(100))
        }
        #expect(try await host.eval(isShown) as? Bool == false)
    }

    @Test("A dev server's address for a source becomes the file in the folder, only while there is one")
    func servedSourcePath() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "ohm-served-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root.appending(path: "src"), withIntermediateDirectories: true)
        try Data().write(to: root.appending(path: "src/App.tsx"))

        func resolve(_ source: String) -> String? {
            PageDevToolsScript.resolveWorkspacePath(source, workspaceRoot: root.path)
        }
        #expect(resolve("http://localhost:3000/src/App.tsx?t=1") == "src/App.tsx")
        #expect(resolve("/src/Gone.tsx") == nil)
        #expect(resolve("/../../etc/passwd") == nil)
    }
}
