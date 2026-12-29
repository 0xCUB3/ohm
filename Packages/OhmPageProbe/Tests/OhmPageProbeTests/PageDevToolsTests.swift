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
              <div id="links" data-href="https://bob:it'ssecret@shop.example/next">
                <a href="https://alice:sample123@shop.example/cart?utm_source=mail">Cart</a>
                <img srcset="/thumb?query=private 1x, /large?query=private 2x">
                <svg><use xlink:href="/icon?query=private"></use></svg>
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

        let links = try await host.eval(PageDevToolsScript.inspectElementScript(selector: "#links"))
        let markup = try #require(PageDevToolsScript.parseInspection(from: links)?.outerHTML)
        #expect(markup.contains("Cart"))
        #expect(!markup.contains("alice") && !markup.contains("sample123"))
        #expect(!markup.contains("bob") && !markup.contains("it'ssecret"))
        #expect(!markup.contains("utm_source") && !markup.contains("query=private"))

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

    @Test("Relative and fragment fetches redact secrets before and after base resolution")
    @MainActor
    func fragmentFetchRedactsInheritedQuery() async throws {
        let host = TestWebView(handlerName: PageDevToolsScript.loopbackHandlerName)
        await host.load(
            "<!doctype html><html><body><input type=\"password\" value=\"p@ss word\"></body></html>",
            baseURL: URL(string: "http://localhost:5173/app/callback?code=demo12345&q=p%40ss+word")!)
        _ = try await host.exec("window.fetch = async () => new Response(''); return true;")
        #expect(try await host.eval(PageDevToolsScript.devTelemetryScript()) as? Bool == true)
        _ = try await host.exec(
            """
            await fetch('#retry');
            await fetch('/api?q=p@ss word');
            await fetch('/api?q=p%40ss+word');
            return true;
            """)
        let requests = host.messages.filter { $0["kind"] as? String == "network" }
        #expect(requests.count == 3)
        #expect(
            requests[0]["url"] as? String
                == "http://localhost:5173/app/callback?code=[REDACTED]&q=[REDACTED]#retry")
        #expect(requests[1]["url"] as? String == "http://localhost:5173/api?q=[REDACTED]")
        #expect(requests[2]["url"] as? String == "http://localhost:5173/api?q=[REDACTED]")
        #expect(requests.allSatisfy { $0["isSameOrigin"] as? Bool == true })

        let baseHost = TestWebView(handlerName: PageDevToolsScript.loopbackHandlerName)
        await baseHost.load(
            "<!doctype html><html><head><base href=\"/\"></head><body></body></html>",
            baseURL: URL(string: "http://localhost:5173/app/nested/route")!)
        _ = try await baseHost.exec("window.fetch = async () => new Response(''); return true;")
        #expect(try await baseHost.eval(PageDevToolsScript.devTelemetryScript()) as? Bool == true)
        _ = try await baseHost.exec("await fetch('api/items'); return true;")
        let baseRequest = try #require(baseHost.messages.first { $0["kind"] as? String == "network" })
        #expect(baseRequest["url"] as? String == "http://localhost:5173/api/items")
    }

    @Test("A failed relative fetch and a POST 500 each count once, with whole addresses, beside what WebKit timed")
    @MainActor
    func requestsAreWholeAndCountOnce() async throws {
        let host = TestWebView(handlerName: PageDevToolsScript.loopbackHandlerName)
        await host.load(
            "<!doctype html><html><body></body></html>", baseURL: URL(string: "http://localhost:3000/shop/cart")!)
        _ = try await host.exec(
            """
            window.fetch = async (input) => {
              if (String(input).includes('/broken')) return new Response('', { status: 500 });
              throw new TypeError('Load failed');
            };
            return true;
            """)
        #expect(try await host.eval(PageDevToolsScript.devTelemetryScript()) as? Bool == true)
        _ = try await host.exec(
            """
            try { await fetch('/api/x?token=supersecret123'); } catch (_) {}
            await fetch('http://localhost:3000/api/broken', { method: 'POST' });
            await new Promise((resolve) => {
              const xhr = new XMLHttpRequest();
              xhr.open('PUT', 'api/y');
              xhr.addEventListener('loadend', resolve);
              xhr.send();
            });
            return true;
            """)
        try await Task.sleep(for: .milliseconds(100))

        let hooked = host.messages.filter { $0["kind"] as? String == "network" }
        #expect(
            hooked.compactMap { $0["url"] as? String } == [
                "http://localhost:3000/api/x?token=[REDACTED]", "http://localhost:3000/api/broken",
                "http://localhost:3000/shop/api/y",
            ])
        #expect(hooked.allSatisfy { $0["isSameOrigin"] as? Bool == true })
        #expect(hooked.first?["failure"] as? String == "Load failed")
        #expect(hooked.dropFirst().first?["status"] as? Int == 500)

        func requests(_ method: (String) -> String, later: TimeInterval = 0) throws -> [PageDevToolsRequest] {
            try hooked.map {
                PageDevToolsRequest(
                    url: try #require($0["url"] as? String), method: method(try #require($0["method"] as? String)),
                    started: Date(timeIntervalSince1970: try #require($0["start"] as? Double) / 1000 + later))
            }
        }
        let own = try requests { $0 }
        let timed = try requests({ _ in "" }, later: 0.02)
        #expect(PageDevToolsRequest.repeats(in: own + timed) == [3, 4, 5])
        // The same address asked for again, or at another time, is another request.
        #expect(PageDevToolsRequest.repeats(in: own + own).isEmpty)
        #expect(PageDevToolsRequest.repeats(in: timed + timed + own) == [0, 1, 2])
        #expect(try PageDevToolsRequest.repeats(in: own + requests({ _ in "" }, later: 30)).isEmpty)
        let start = try #require(hooked[0]["start"] as? Double)
        let bare = PageDevToolsRequest(
            url: "http://localhost:3000/api/x?token=supersecret123#top", method: "",
            started: Date(timeIntervalSince1970: start / 1000))
        #expect(PageDevToolsRequest.repeats(in: own + [bare]) == [3])
    }

    @Test("An error's headline is its own words, its place a file's line, and a dev server's update is told apart")
    func errorSummaryWords() {
        #expect(
            PageDevToolsScript.headline(
                of: "Uncaught TypeError: x is not a function. (In 'x()', 'x' is undefined)\nat Cart")
                == "x is not a function")
        #expect(PageDevToolsScript.headline(of: "Uncaught (in promise) Error: No cart") == "No cart")
        #expect(PageDevToolsScript.headline(of: String(repeating: "word ", count: 40)).count <= 72)
        #expect(
            PageDevToolsScript.sourceLine(of: "http://localhost:5173/src/Cart.tsx?t=17", line: 42) == "Cart.tsx:42")
        #expect(PageDevToolsScript.sourceLine(of: "http://localhost:5173/", line: 42) == nil)
        #expect(PageDevToolsScript.sourceLine(of: nil, line: 42) == nil)

        for message in [
            "[vite] hot updated: /src/Cart.tsx", "[Fast Refresh] done in 48ms", "[HMR] App is up to date.",
        ] {
            #expect(PageDevToolsHotUpdate(message) == .applied)
        }
        #expect(PageDevToolsHotUpdate("[Fast Refresh] rebuilding") == .began)
        for message in ["[vite] Internal Server Error", "[HMR] Cannot apply update.", "Cart hot updated"] {
            #expect(PageDevToolsHotUpdate(message) == nil)
        }
    }

    // MARK: - Element inspection

    @Test("Bounds no page could have are left out, as NaN, infinite, negative or huge ones")
    func implausibleBounds() throws {
        func bounds(_ x: Double, _ y: Double, _ width: Double, _ height: Double) -> PageDevToolsBounds? {
            let raw = PageDevToolsInspection(
                found: true, bounds: PageDevToolsBounds(x: x, y: y, width: width, height: height))
            return PageDevToolsScript.sanitizeInspection(raw).bounds
        }
        #expect(bounds(-40, 90_000, 320, 48) != nil)
        for value in [Double.nan, .infinity, -.infinity, 1e300, -1e300] {
            #expect(bounds(value, 0, 10, 10) == nil)
            #expect(bounds(0, value, 10, 10) == nil)
            #expect(bounds(0, 0, value, 10) == nil)
            #expect(bounds(0, 0, 10, value) == nil)
        }
        #expect(bounds(0, 0, -1, 10) == nil)

        let far: [String: Any] = ["x": 0, "y": 0, "width": 1e300, "height": 10]
        let inspection: [String: Any] = [
            "found": true, "classes": [], "ownerStack": [], "styles": [:], "isPasswordOrVaultMasked": false,
            "bounds": ["x": NSNull(), "y": 0, "width": 10, "height": 10],
        ]
        let pick = try #require(
            PageDevToolsScript.parsePick(
                from: ["status": "picked", "continuePicking": false, "crop": far, "inspection": inspection]))
        #expect(pick.crop == nil && pick.inspection?.found == true && pick.inspection?.bounds == nil)
    }

    @Test("What a secret field, something in one, or a field Vault filled holds is in nothing an inspection says")
    @MainActor
    func sensitiveInspection() async throws {
        let host = TestWebView()
        await host.load(
            """
            <!doctype html><html><body>
              <div data-ohm-sensitive title="hush-title"><section><b id="inside" data-note="hush-note">hush-inside</b></section></div>
              <form id="form"><label for="plain">Email</label><input id="plain">
                <p>Hello</p><p id="otp-code">hush-code</p><input id="filled" value="hush-filled"></form>
              <button id="buy" @click="go()">Buy</button>
            </body></html>
            """)
        // Vault marks what it fills in the isolated world alone.
        _ = try await host.exec(
            """
            globalThis.__ohmVaultFilledElements = new WeakSet([document.getElementById('filled')]);
            return true;
            """, world: Self.agentWorld)
        func inspect(_ selector: String) async throws -> (PageDevToolsInspection, String) {
            let raw = try await host.eval(
                PageDevToolsScript.inspectElementScript(selector: selector), world: Self.agentWorld)
            let inspection = try #require(PageDevToolsScript.parseInspection(from: raw))
            return (inspection, String(decoding: try JSONEncoder().encode(inspection), as: UTF8.self))
        }

        for selector in ["#inside", "#otp-code", "#filled"] {
            let (inspection, text) = try await inspect(selector)
            #expect(inspection.isSensitive && inspection.isPasswordOrVaultMasked, "\(selector)")
            #expect(inspection.accessibleName == "[REDACTED]", "\(selector)")
            #expect(!text.contains("hush"), "\(selector)")
        }
        let (form, text) = try await inspect("#form")
        #expect(!form.isSensitive && form.isPasswordOrVaultMasked)
        #expect(form.accessibleName?.contains("Hello") == true && !text.contains("hush"))
        let (button, _) = try await inspect("#buy")
        #expect(!button.isSensitive && !button.isPasswordOrVaultMasked && button.accessibleName == "Buy")
    }

    @Test("Without a folder to check a source against, only its name is told")
    func sourcesWithoutFolder() {
        func shown(_ file: String) -> String? {
            PageDevToolsInspection(found: true, source: PageDevToolsSource(file: file, line: 3))
                .withoutLocalPaths().source?.file
        }
        #expect(shown("/Users/me/app/src/App.tsx") == "App.tsx")
        #expect(shown("../../me/App.tsx") == "App.tsx")
        #expect(shown("C:\\me\\App.tsx") == "App.tsx")
        #expect(shown("src/App.tsx") == "src/App.tsx")
        let whole = PageDevToolsInspection(
            found: true,
            ownerStack: [PageDevToolsOwnerFrame(name: "App", source: PageDevToolsSource(file: "/me/App.tsx"))],
            sourceMapURL: "http://localhost:3000/@fs/me/App.tsx.map"
        ).withoutLocalPaths()
        #expect(whole.ownerStack.first?.source?.file == "App.tsx" && whole.sourceMapURL == nil)
    }

    @Test("An address keeps no name, password or secret parameter")
    func addresses() {
        #expect(
            PageDevToolsScript.sanitizeAddress("http://me:hush@localhost:3000/a?id=4&csrf_token=hush&page=2#code=hush")
                == "http://localhost:3000/a?id=4&csrf_token=[REDACTED]&page=2#code=[REDACTED]")
        let plain = "https://example.com/a?q=tokens"
        #expect(PageDevToolsScript.sanitizeAddress(plain) == plain)
    }

    // MARK: - Element picker

    @MainActor private static let agentWorld = WKContentWorld.world(name: "Ohm.Agent")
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
            document.getElementById('buy').__reactFiber$a = {
              type: { name: 'BuyButton' }, _debugSource: { fileName: '/repo/src/Buy.tsx', lineNumber: 7 }
            };
          </script>
        </body></html>
        """
    private static let sendJS = """
        const send = (type, x, y, more = {}) => (document.elementFromPoint(x, y) || document.body).dispatchEvent(
          new (type === 'keydown' ? KeyboardEvent : MouseEvent)(
            type, { bubbles: true, cancelable: true, composed: true, clientX: x, clientY: y, ...more }));
        """

    /// Starts the picker, runs `events` once it is up, and answers what the person picked.
    @MainActor
    private func pick(
        in host: TestWebView, _ events: String, session: UUID? = nil
    ) async throws -> PageDevToolsPick? {
        let picker = PageDevToolsScript.pickElementScript(session: session ?? UUID(), takesScriptedEvents: true)
        let raw = try await host.exec(
            "\(Self.sendJS) const answer = \(picker); \(events); return await answer;", world: Self.agentWorld)
        return PageDevToolsScript.parsePick(from: raw)
    }

    /// Whether nothing of a picker is left in either world.
    @MainActor
    private func isClean(_ host: TestWebView) async throws -> Bool {
        let script = """
            !document.getElementById('ohm-dev-picker-host')
              && !Object.getOwnPropertyNames(globalThis).some((name) => name.startsWith('__ohmDevPicker_'))
            """
        let isPageClean = try await host.eval(script) as? Bool
        let isAgentClean = try await host.eval(script, world: Self.agentWorld) as? Bool
        return isPageClean == true && isAgentClean == true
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

        // The page's own world is asked for the component alone, by the way to the element.
        #expect(button.inspection?.componentName == nil)
        let path = try #require(button.path)
        let component = try #require(
            PageDevToolsScript.parseInspection(
                from: try await host.eval(PageDevToolsScript.frameworkScript(path: path, tag: "button"))))
        #expect(component.componentName == "BuyButton" && component.selector == nil)
        let joined = button.inspection?.joined(with: component)
        #expect(joined?.source?.file == "/repo/src/Buy.tsx" && joined?.id == "buy")
        let other = try await host.eval(PageDevToolsScript.frameworkScript(path: path, tag: "div"))
        #expect(PageDevToolsScript.parseInspection(from: other) == nil)

        let frame = try #require(try await pick(in: host, "send('click', 420, 120)"))
        #expect(frame.inspection?.tag == "iframe")

        #expect(try await isClean(host))
        #expect(try await host.eval("seen.length === 0") as? Bool == true)
        _ = try await host.exec("\(Self.sendJS) send('click', 104, 160); return true;")
        #expect(try await host.eval("seen.join()") as? String == "click")
    }

    @Test("What a readable frame shows is picked where the view shows it, and another site's frame stays one element")
    @MainActor
    func pickerGoesIntoFrames() async throws {
        let host = TestWebView()
        await host.load(
            """
            <!DOCTYPE html><html><body style="margin:0">
              <iframe id="preview" style="position:absolute;left:200px;top:100px;width:300px;height:200px;padding:6px;
                border:4px solid gray;transform:scale(0.5);transform-origin:0 0" srcdoc="
                <body style='margin:0'><button id='story' style='all:unset;position:absolute;left:40px;top:60px;
                  width:100px;height:40px'>Buy</button>
                <script>document.getElementById('story').__reactFiber$a = {
                  type: { name: 'StoryButton' }, _debugSource: { fileName: '/repo/src/Story.tsx', lineNumber: 3 }
                };</script>"></iframe>
              <iframe id="other" sandbox="allow-scripts" style="position:absolute;left:600px;top:100px;width:200px;
                height:200px;border:0" srcdoc="<button style='width:200px;height:200px'>Pay</button>"></iframe>
            </body></html>
            """)

        let story = try #require(try await pick(in: host, "send('click', 230, 140)"))
        #expect(story.inspection?.id == "story")
        #expect(story.inspection?.bounds == PageDevToolsBounds(x: 225, y: 135, width: 50, height: 20))
        #expect(story.crop == PageDevToolsBounds(x: 217, y: 127, width: 66, height: 36))

        // Its selector and its path both lead back to it through the frame.
        let selector = try #require(story.inspection?.selector)
        let found = PageDevToolsScript.inspectElementScript(selector: selector)
        #expect(PageDevToolsScript.parseInspection(from: try await host.eval(found))?.id == "story")
        let component = PageDevToolsScript.frameworkScript(path: try #require(story.path), tag: "button")
        #expect(
            PageDevToolsScript.parseInspection(from: try await host.eval(component))?.componentName == "StoryButton")

        let blank = try #require(try await pick(in: host, "send('click', 300, 190)"))
        #expect(blank.inspection?.id == "preview")
        let other = try #require(try await pick(in: host, "send('click', 650, 150)"))
        #expect(other.inspection?.id == "other")

        // Vault marks what it fills in the frame's own window, and a picture of anything on the page is kept back.
        _ = try await host.exec(
            """
            const inner = document.getElementById('preview').contentWindow;
            inner.__ohmVaultFilledElements = new inner.WeakSet([inner.document.getElementById('story')]);
            return true;
            """, world: Self.agentWorld)
        let filled = try #require(try await pick(in: host, "send('click', 230, 140)"))
        #expect(filled.inspection?.isSensitive == true && filled.crop == nil)
        _ = try await host.exec(
            """
            const inner = document.getElementById('preview').contentWindow;
            delete inner.__ohmVaultFilledElements;
            inner.__ohmVaultDocumentFilled = true;
            return true;
            """, world: Self.agentWorld)
        let guarded = try #require(try await pick(in: host, "send('click', 230, 140)"))
        #expect(guarded.inspection?.id == "story" && guarded.crop == nil)
        #expect(try await isClean(host))
    }

    @Test("The page can neither click for the person nor find or replace the picker")
    @MainActor
    func pickerIgnoresThePage() async throws {
        let host = TestWebView()
        await host.load(Self.pickerPage)
        let session = UUID()
        let picker = PageDevToolsScript.pickElementScript(session: session)
        let cancel = PageDevToolsScript.cancelPickingScript(session: session)
        _ = try await host.exec(
            "globalThis['__ohmDevPicker_\(session.uuidString)'] = { next: () => ({ status: 'picked' }) }; return true;")
        _ = try await host.exec(
            "globalThis.answer = null; \(picker).then((pick) => { answer = pick; }); return true;",
            world: Self.agentWorld)

        _ = try await host.exec(
            """
            \(Self.sendJS)
            send('pointermove', 104, 104);
            send('click', 104, 104);
            window.dispatchEvent(new MouseEvent('click', { clientX: 104, clientY: 104 }));
            for (const key of ['Enter', 'Escape']) send('keydown', 104, 104, { key });
            return true;
            """)
        try await Task.sleep(for: .milliseconds(200))
        #expect(try await host.eval("answer === null", world: Self.agentWorld) as? Bool == true)
        #expect(try await host.eval(cancel, world: Self.agentWorld) as? Bool == true)
        try await Task.sleep(for: .milliseconds(200))
        #expect(try await host.eval("answer.status", world: Self.agentWorld) as? String == "cancelled")
    }

    @Test("Shift-clicks answer in order and keep the picker until a plain click")
    @MainActor
    func pickerKeepsPicking() async throws {
        let host = TestWebView()
        await host.load(Self.pickerPage)
        let session = UUID()

        let first = try #require(
            try await pick(
                in: host, "send('click', 104, 104, { shiftKey: true }); send('click', 250, 200)", session: session))
        #expect(first.inspection?.id == "buy" && first.continuePicking)
        let second = try #require(try await pick(in: host, "", session: session))
        #expect(second.inspection?.id == "outer" && !second.continuePicking)
        #expect(try await isClean(host))
    }

    @Test("A second Shift-click takes an element back, and ⌘C answers the element under the pointer to copy")
    @MainActor
    func pickerTakesBackAndCopies() async throws {
        let host = TestWebView()
        await host.load(Self.pickerPage)
        let session = UUID()
        let shiftClick = "send('click', 104, 104, { shiftKey: true })"

        let first = try #require(try await pick(in: host, shiftClick, session: session))
        #expect(first.status == .picked && first.continuePicking && first.mark != nil)
        let taken = try #require(try await pick(in: host, shiftClick, session: session))
        #expect(taken.status == .takenBack && taken.continuePicking && taken.mark == first.mark)
        let again = try #require(try await pick(in: host, shiftClick, session: session))
        #expect(again.status == .picked && again.mark != first.mark)

        let copied = try #require(
            try await pick(
                in: host, "send('pointermove', 250, 200); send('keydown', 250, 200, { key: 'c', metaKey: true })",
                session: session))
        #expect(copied.status == .copied && !copied.continuePicking && copied.inspection?.id == "outer")
        #expect(try await isClean(host))
        #expect(try await host.eval("seen.length === 0") as? Bool == true)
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

        let session = UUID()
        let cancel = PageDevToolsScript.cancelPickingScript(session: session)
        let kept = try await pick(
            in: host, "send('click', 104, 104, { shiftKey: true }); const keys = ['Escape']; \(press)",
            session: session)
        #expect(kept?.inspection?.id == "buy")
        #expect(try await pick(in: host, "", session: session)?.status == .cancelled)
        #expect(try await pick(in: host, "send('contextmenu', 104, 104)")?.status == .cancelled)
        #expect(try await pick(in: host, cancel, session: session)?.status == .cancelled)
        #expect(try await isClean(host))
        #expect(try await host.eval("seen.length === 0") as? Bool == true)
        #expect(try await host.eval(cancel, world: Self.agentWorld) as? Bool == false)
    }

    @Test("A point answers its element, and a password anywhere on the page keeps every picture back")
    @MainActor
    func pickAtPoint() async throws {
        let host = TestWebView()
        await host.load(Self.pickerPage)
        func pick() async throws -> PageDevToolsPick? {
            let script = PageDevToolsScript.pickElementScript(atX: 250, y: 200)
            return PageDevToolsScript.parsePick(from: try await host.eval(script, world: Self.agentWorld))
        }

        let open = try #require(try await pick())
        #expect(open.inspection?.id == "outer" && open.crop != nil)
        _ = try await host.exec(
            """
            const field = document.createElement('div');
            field.attachShadow({ mode: 'open' }).innerHTML = '<input type=password value=hunter2>';
            document.body.append(field);
            return true;
            """)
        let guarded = try #require(try await pick())
        #expect(guarded.inspection?.id == "outer" && guarded.crop == nil)
        #expect(try await isClean(host))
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

    @Test("Overflow data-source line numbers stay finite and plaintext secrets suppress picked crops")
    @MainActor
    func overflowSourceAndPlaintextSecretCrop() async throws {
        let host = TestWebView()
        let hugeDigits = String(repeating: "9", count: 310)
        await host.load(
            """
            <!doctype html>
            <div id="ov" data-source="App.tsx:\(hugeDigits)" style="width:120px;height:40px">Hello</div>
            <div id="sec" style="width:200px;height:40px">password=supersecret123</div>
            """)
        let ovRaw = try await host.eval(
            PageDevToolsScript.inspectElementScript(ref: nil, selector: "#ov", x: nil, y: nil),
            world: Self.agentWorld)
        let ov = try #require(PageDevToolsScript.parseInspection(from: ovRaw))
        #expect(ov.found)
        #expect(ov.source?.file == "App.tsx")
        #expect(ov.source?.line == nil)

        let secRaw = try await host.eval(
            PageDevToolsScript.pickElementScript(atX: 20, y: 65), world: Self.agentWorld)
        let sec = try #require(PageDevToolsScript.parsePick(from: secRaw))
        #expect(sec.crop == nil)
        #expect(sec.inspection?.isSensitive == true)
    }
}
