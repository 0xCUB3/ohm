import Foundation
import Testing

@testable import OhmPageProbe

@Suite("Network tap models and scripts")
struct NetworkTapModelTests {
    private func entry(_ id: Int, _ url: String, body: String, graphQL: Bool = false, redacted: Int = 0)
        -> NetworkTapEntry
    {
        NetworkTapEntry(
            id: id, url: url, method: "GET", status: 200, contentType: "application/json",
            bodyPreview: body, byteLength: body.utf8.count, timestampMs: Double(id),
            redactedSecretCount: redacted, isGraphQL: graphQL)
    }

    @Test("Decoder keeps well-formed rows, drops malformed ones, and tolerates garbage")
    func decodeEntriesIsLossy() {
        let json = """
            [{"id":1,"url":"https://a.test/api","method":"GET","status":200,"contentType":"application/json",
              "bodyPreview":"{}","byteLength":2,"timestampMs":12.5,"redactedSecretCount":0,"isGraphQL":false},
             {"id":"bogus"}]
            """
        let rows = NetworkTapScript.decodeEntries(fromJSON: json)
        #expect(rows.count == 1)
        #expect(rows.first?.timestampMs == 12.5)
        #expect(NetworkTapScript.decodeEntries(fromJSON: "not json").isEmpty)
        #expect(NetworkTapScript.decodeEntries(fromJSON: "{}").isEmpty)
    }

    @Test("Scripts embed caps and filters as JSON literals and never touch headers")
    func scriptShape() {
        let install = NetworkTapScript.installScript(maxEntries: 7, maxBodyBytes: 4096)
        #expect(install.contains("Math.max(1, 7)"))
        #expect(install.contains("Math.max(256, 4096)"))
        #expect(install.contains("__ohmNetTap"))
        #expect(!install.contains("getAllResponseHeaders"))
        #expect(!install.contains("setRequestHeader"))
        let read = NetworkTapScript.readScript(sinceMs: 5, urlContains: "a\"b</script>")
        #expect(read.contains("const since = 5.0;"))
        #expect(read.contains(#"const needle = "a\"b<\/script>";"#))
        #expect(NetworkTapScript.readScript().contains("const needle = null;"))
    }

    @Test("Fusion summary keeps the latest response per URL, shortens same-origin URLs, and flags GraphQL/redactions")
    func fusionSummaryFormat() {
        let snap = PageSnapshot(
            generation: 2, url: "https://shop.test/orders", title: "Orders", origin: "https://shop.test",
            tree: "[e1] button \"Refresh\"", diff: "", refs: [], truncated: false)
        let fused = FusedPageObservation(
            snapshot: snap,
            networkEntries: [
                entry(1, "https://shop.test/api/orders", body: #"{"v":1}"#),
                entry(2, "https://cdn.other.test/graphql", body: #"{"data":{}}"#, graphQL: true, redacted: 2),
                entry(3, "https://shop.test/api/orders", body: #"{"v":2}"#),
            ])
        let summary = fused.fusionSummary()
        #expect(summary.hasPrefix("page: Orders | https://shop.test/orders\nax tree (gen 2):\n[e1] button \"Refresh\""))
        #expect(summary.contains("api responses (2):"))
        #expect(summary.contains("[n3] GET 200 /api/orders application/json 7B\n{\"v\":2}"))
        #expect(!summary.contains(#"{"v":1}"#))
        #expect(summary.contains("[n2] GET 200 https://cdn.other.test/graphql application/json 11B graphql redacted=2"))
        #expect(fused.estimatedTokens == summary.count / 4)
    }
}

#if os(macOS)
    import WebKit

    /// Serves fixture routes from a custom scheme so page `fetch`/XHR stay same-origin and in-process.
    private final class TapFixtureServer: NSObject, WKURLSchemeHandler, @unchecked Sendable {
        struct Route {
            var status = 200
            var contentType = "application/json"
            var body: String
        }

        private let routes: [String: Route]

        init(routes: [String: Route]) {
            self.routes = routes
        }

        func webView(_ webView: WKWebView, start urlSchemeTask: any WKURLSchemeTask) {
            guard let url = urlSchemeTask.request.url else { return }
            let route = routes[url.path] ?? Route(status: 404, body: #"{"error":"not found"}"#)
            let body = Data(route.body.utf8)
            let headers = [
                "Content-Type": route.contentType,
                "Content-Length": "\(body.count)",
                "Set-Cookie": "sid=COOKIESECRET123; HttpOnly",
            ]
            let response = HTTPURLResponse(
                url: url, statusCode: route.status, httpVersion: "HTTP/1.1", headerFields: headers)!
            urlSchemeTask.didReceive(response)
            urlSchemeTask.didReceive(body)
            urlSchemeTask.didFinish()
        }

        func webView(_ webView: WKWebView, stop urlSchemeTask: any WKURLSchemeTask) {}
    }

    /// Offscreen page loaded from `ohmtap://app/` with the tap injected at document start in the page world,
    /// exactly as an engine would install it.
    @MainActor
    private final class TapPage: NSObject, WKNavigationDelegate {
        let web: WKWebView
        private let server: TapFixtureServer
        private var loaded: CheckedContinuation<Void, Never>?

        init(index: String = "<h1>Tap</h1>", routes: [String: TapFixtureServer.Route] = [:], maxEntries: Int = 24) async
        {
            var all = routes
            all["/"] = .init(contentType: "text/html", body: index)
            server = TapFixtureServer(routes: all)
            let config = WKWebViewConfiguration()
            config.setURLSchemeHandler(server, forURLScheme: "ohmtap")
            config.userContentController.addUserScript(
                WKUserScript(
                    source: NetworkTapScript.installScript(maxEntries: maxEntries),
                    injectionTime: .atDocumentStart,
                    forMainFrameOnly: true,
                    in: .page
                ))
            web = WKWebView(frame: CGRect(x: 0, y: 0, width: 1024, height: 768), configuration: config)
            super.init()
            web.navigationDelegate = self
            await withCheckedContinuation { continuation in
                loaded = continuation
                web.load(URLRequest(url: URL(string: "ohmtap://app/")!))
            }
        }

        nonisolated func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            MainActor.assumeIsolated {
                loaded?.resume()
                loaded = nil
            }
        }

        /// Runs an async function body in the page world (where `fetch`/XHR are wrapped).
        @discardableResult
        func pageAsync(_ body: String) async -> Any? {
            try? await web.callAsyncJavaScript(body, arguments: [:], in: nil, contentWorld: .page)
        }

        func eval(_ script: String, world: WKContentWorld = .page) async -> Any? {
            try? await web.callAsyncJavaScript(
                "return eval(__s)", arguments: ["__s": script], in: nil, contentWorld: world)
        }

        func rawRead(sinceMs: Double? = nil, urlContains: String? = nil) async -> String {
            await eval(NetworkTapScript.readScript(sinceMs: sinceMs, urlContains: urlContains)) as? String ?? ""
        }

        func entries(sinceMs: Double? = nil, urlContains: String? = nil) async -> [NetworkTapEntry] {
            NetworkTapScript.decodeEntries(fromJSON: await rawRead(sinceMs: sinceMs, urlContains: urlContains))
        }

        /// Body reads finish after the page's own promise resolves, so poll until `done` holds (5 s cap).
        func waitForEntries(_ done: ([NetworkTapEntry]) -> Bool) async -> [NetworkTapEntry] {
            var rows = await entries()
            for _ in 0..<100 where !done(rows) {
                try? await Task.sleep(for: .milliseconds(50))
                rows = await entries()
            }
            return rows
        }

        func waitFor(_ expression: String) async -> Bool {
            for _ in 0..<100 {
                if await eval("Boolean(\(expression))") as? Bool == true { return true }
                try? await Task.sleep(for: .milliseconds(50))
            }
            return false
        }

        func snapshot(interactiveOnly: Bool = true) async -> PageSnapshot? {
            let raw = await eval(
                ProbeScript.snapshotScript(generation: 1, interactiveOnly: interactiveOnly), world: .defaultClient)
            return ProbeScript.decodeSnapshot(from: raw)
        }
    }

    @Suite("Network tap live (WKWebView)", .serialized)
    @MainActor
    struct NetworkTapLiveTests {
        @Test(
            "fetch: captures JSON, detects GraphQL by URL/body/type, skips assets + analytics, and caps the ring buffer"
        )
        func fetchInterception() async {
            var routes: [String: TapFixtureServer.Route] = [
                "/api/user": .init(body: #"{"id":7,"name":"Ada"}"#),
                "/graphql": .init(body: #"{"data":{"viewer":{"id":"u1"}}}"#),
                "/api/persisted": .init(body: #"{"data":{"feed":[]}}"#),
                "/api/typed": .init(
                    contentType: "application/graphql-response+json; charset=utf-8", body: #"{"data":{}}"#),
                "/logo.png": .init(contentType: "image/png", body: "PNG"),
                "/site.css": .init(contentType: "text/css", body: "body{}"),
                "/app.js": .init(contentType: "text/javascript", body: "1"),
                "/font": .init(contentType: "font/woff2", body: "w"),
                "/page-fragment": .init(contentType: "text/html", body: "<p>x</p>"),
                "/collect": .init(body: #"{"ok":true}"#),
                "/sentinel": .init(contentType: "text/plain", body: "done"),
            ]
            for i in 0..<8 { routes["/api/item\(i)"] = .init(body: #"{"i":\#(i)}"#) }
            let page = await TapPage(routes: routes, maxEntries: 5)

            #expect(await page.eval(NetworkTapScript.installScript(maxEntries: 5)) as? String == "already-installed")
            await page.pageAsync(
                """
                await (await fetch('/api/user')).json();
                await (await fetch('/graphql', { method: 'POST', headers: { 'Content-Type': 'application/json' },
                  body: JSON.stringify({ query: 'query Viewer { viewer { id } }' }) })).json();
                await (await fetch(new Request('/api/persisted', { method: 'POST',
                  body: JSON.stringify({ operationName: 'Feed', extensions: { persistedQuery: { sha256Hash: 'abc' } } }) }))).json();
                await (await fetch('/api/typed')).text();
                """)
            let first = await page.waitForEntries { $0.count >= 4 }
            #expect(first.count == 4)
            let user = first.first { $0.url == "ohmtap://app/api/user" }
            #expect(user?.method == "GET")
            #expect(user?.status == 200)
            #expect(user?.contentType == "application/json")
            #expect(user?.bodyPreview == #"{"id":7,"name":"Ada"}"#)
            #expect(user?.isGraphQL == false)
            #expect(first.first { $0.url.hasSuffix("/graphql") }?.isGraphQL == true)
            #expect(first.first { $0.url.hasSuffix("/graphql") }?.method == "POST")
            #expect(first.first { $0.url.hasSuffix("/api/persisted") }?.isGraphQL == true)
            #expect(first.first { $0.url.hasSuffix("/api/typed") }?.contentType == "application/graphql-response+json")
            #expect(first.first { $0.url.hasSuffix("/api/typed") }?.isGraphQL == true)

            // Re-running the installer must not double-wrap: one fetch yields one entry.
            #expect(Set(first.map(\.url)).count == first.count)

            await page.pageAsync(
                """
                for (const p of ['/logo.png', '/site.css', '/app.js', '/font', '/page-fragment', '/collect?v=1&tid=UA-1']) {
                  await (await fetch(p)).text();
                }
                await (await fetch('/sentinel')).text();
                """)
            let afterSkips = await page.waitForEntries { $0.contains { $0.url.hasSuffix("/sentinel") } }
            #expect(afterSkips.count == 5)
            #expect(
                afterSkips.allSatisfy {
                    ["application/json", "application/graphql-response+json", "text/plain"].contains($0.contentType)
                })
            #expect(
                !afterSkips.contains {
                    $0.url.contains("collect") || $0.url.contains("logo") || $0.url.contains("fragment")
                })

            // Filters.
            #expect(await page.entries(urlContains: "/graphql").count == 1)
            let cutoff = first.map(\.timestampMs).max() ?? 0
            #expect(await page.entries(sinceMs: cutoff).map(\.url) == ["ohmtap://app/sentinel"])

            // Ring buffer keeps only the newest maxEntries, with monotonic ids.
            await page.pageAsync("for (let i = 0; i < 8; i++) await (await fetch('/api/item' + i)).json();")
            let capped = await page.waitForEntries { $0.contains { $0.url.hasSuffix("/api/item7") } }
            #expect(capped.count == 5)
            #expect(capped.map(\.url) == (3..<8).map { "ohmtap://app/api/item\($0)" })
            #expect(capped.map(\.id) == capped.map(\.id).sorted())
            #expect(capped.last?.id == 13)

            #expect(await page.eval(NetworkTapScript.clearScript()) as? Int == 5)
            #expect(await page.entries().isEmpty)
        }

        @Test("XMLHttpRequest: captures text and json responseTypes, POST bodies, and reused XHR objects exactly once")
        func xhrInterception() async {
            let page = await TapPage(routes: [
                "/api/orders": .init(body: #"{"orders":[{"id":1,"total":19.5},{"id":2,"total":7}]}"#),
                "/api/cart": .init(body: #"{"items":3}"#),
                "/gql": .init(body: #"{"data":{"cart":{"items":3}}}"#),
                "/api/report.csv": .init(contentType: "text/csv", body: "id,total\n1,19.5"),
                "/img": .init(contentType: "image/jpeg", body: "JPEG"),
            ])
            let result = await page.pageAsync(
                """
                const send = (method, url, type, body) => new Promise((resolve) => {
                  const xhr = new XMLHttpRequest();
                  xhr.open(method, url);
                  if (type) xhr.responseType = type;
                  xhr.onloadend = () => resolve(type === 'json' ? JSON.stringify(xhr.response) : xhr.responseText);
                  xhr.send(body);
                });
                const a = await send('GET', '/api/orders', '');
                const b = await send('GET', '/api/cart', 'json');
                await send('POST', '/gql', 'text', JSON.stringify({ query: '{ cart { items } }' }));
                await send('GET', '/api/report.csv', '');
                await send('GET', '/img', '');
                const reused = new XMLHttpRequest();
                for (const path of ['/api/cart', '/api/orders']) {
                  await new Promise((resolve) => { reused.open('GET', path); reused.onloadend = resolve; reused.send(); });
                }
                return JSON.parse(a).orders.length + JSON.parse(b).items;
                """)
            #expect(result as? Int == 5, "the page still reads its own responses")

            let rows = await page.waitForEntries { $0.count >= 6 }
            #expect(rows.count == 6)
            #expect(
                rows.map(\.url)
                    == ["/api/orders", "/api/cart", "/gql", "/api/report.csv", "/api/cart", "/api/orders"].map {
                        "ohmtap://app" + $0
                    })
            #expect(rows[0].bodyPreview == #"{"orders":[{"id":1,"total":19.5},{"id":2,"total":7}]}"#)
            #expect(rows[1].bodyPreview == #"{"items":3}"#)
            #expect(rows[2].method == "POST")
            #expect(rows[2].isGraphQL)
            #expect(!rows[0].isGraphQL)
            #expect(rows[3].contentType == "text/csv")
            #expect(rows[3].bodyPreview == "id,total\n1,19.5")
        }

        @Test(
            "Redaction: nested JSON secrets, Bearer/JWT strings, text bodies, and request/response headers never leak")
        func secretRedaction() async {
            let nested = """
                {"user":{"name":"Ada","password":"hunter2 SECRET","profile":{"access_token":"tok_live_ABC123XYZ",
                  "note":"Authorization: Bearer eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxIn0.sigSECRETsig","tokenCount":5}},
                 "cards":[{"cardNumber":"4111111111111111","cvv":987,"last4":"1111"}],
                 "api_key":"sk_live_999SECRET","nextPageToken":"cursor-2","cookieConsent":true}
                """
            let page = await TapPage(routes: [
                "/api/account": .init(body: nested),
                "/oauth/callback": .init(
                    contentType: "text/plain",
                    body:
                        "user=ada&password=pw-SECRET-77&access_token=at-SECRET-88\nAuthorization: Bearer zz-SECRET-token-99"
                ),
                "/api/huge": .init(
                    body: #"{"blob":""# + String(repeating: "x", count: 20_000) + #"","refresh_token":"rt-SECRET-55"}"#),
            ])
            await page.pageAsync(
                """
                await (await fetch('/api/account', { headers: { 'Authorization': 'Bearer REQHEADERSECRET', 'X-Api-Key': 'REQKEYSECRET' } })).json();
                await new Promise((resolve) => {
                  const xhr = new XMLHttpRequest();
                  xhr.open('GET', '/oauth/callback');
                  xhr.setRequestHeader('Authorization', 'Bearer XHRHEADERSECRET');
                  xhr.onloadend = resolve;
                  xhr.send();
                });
                await (await fetch('/api/huge')).text();
                """)
            let rows = await page.waitForEntries { $0.count >= 3 }
            #expect(rows.count == 3)

            let account = rows.first { $0.url.hasSuffix("/api/account") }
            #expect(account?.redactedSecretCount == 6)
            let body = account?.bodyPreview ?? ""
            #expect(body.contains(#""name":"Ada""#))
            #expect(body.contains(#""last4":"1111""#))
            #expect(body.contains(#""tokenCount":5"#))
            #expect(body.contains(#""nextPageToken":"cursor-2""#))
            #expect(body.contains(#""cookieConsent":true"#))
            #expect(body.contains(#""note":"Authorization: Bearer [REDACTED]""#))
            #expect(body.contains(#""cvv":"[REDACTED]""#))

            let text = rows.first { $0.url.hasSuffix("/oauth/callback") }
            #expect(text?.redactedSecretCount == 3)
            #expect(
                text?.bodyPreview
                    == "user=ada&password=[REDACTED]&access_token=[REDACTED]\nAuthorization: Bearer [REDACTED]")

            let huge = rows.first { $0.url.hasSuffix("/api/huge") }
            #expect(huge?.redactedSecretCount == 1, "secrets past the preview cap are redacted before truncation")
            #expect(huge?.bodyPreview.hasSuffix(" …[truncated]") == true)
            #expect((huge?.byteLength ?? 0) > 20_000)
            #expect((huge?.bodyPreview.utf8.count ?? .max) <= 8192 + 32)

            let raw = await page.rawRead()
            let snapshot = PageSnapshot(
                generation: 1, url: "ohmtap://app/", title: "Tap", origin: "ohmtap://app",
                tree: "", diff: "", refs: [], truncated: false)
            let summary = FusedPageObservation(snapshot: snapshot, networkEntries: rows).fusionSummary()
            let secrets = [
                "hunter2", "tok_live_ABC123XYZ", "eyJhbGciOi", "sigSECRETsig", "4111111111111111",
                "sk_live_999SECRET", "pw-SECRET-77", "at-SECRET-88", "zz-SECRET-token-99", "rt-SECRET-55",
                "REQHEADERSECRET", "REQKEYSECRET", "XHRHEADERSECRET", "COOKIESECRET123", "SECRET",
            ]
            for secret in secrets {
                #expect(!raw.contains(secret), "leaked \(secret) in tap buffer")
                #expect(!summary.contains(secret), "leaked \(secret) in fusion summary")
            }
        }

        @Test("SPA table: fused AX tree + API JSON carries all 40 rows in far fewer tokens than the rendered DOM")
        func spaTableTokenSavings() async throws {
            let plans = ["Starter", "Growth", "Scale", "Enterprise"]
            let statuses = ["active", "trialing", "past_due", "canceled"]
            let first = ["Ada", "Grace", "Alan", "Katherine", "Linus", "Barbara", "Ken", "Margaret", "Dennis", "Radia"]
            let last = [
                "Lovelace", "Hopper", "Turing", "Johnson", "Torvalds", "Liskov", "Thompson", "Hamilton", "Ritchie",
                "Perlman",
            ]
            let accounts: [[String: Any]] = (0..<40).map { i in
                let name = "\(first[i % 10]) \(last[(i * 3 + i / 10) % 10])"
                return [
                    "id": 1000 + i,
                    "name": name,
                    "email": name.lowercased().replacingOccurrences(of: " ", with: ".") + "\(i)@example.com",
                    "plan": plans[i % 4],
                    "mrr": 49 * (i % 7 + 1),
                    "status": statuses[i % 4],
                    "seats": i % 12 + 1,
                ]
            }
            let api = String(
                data: try JSONSerialization.data(
                    withJSONObject: ["total": 40, "accounts": accounts], options: [.sortedKeys]), encoding: .utf8)!

            // Typical utility-class SPA markup: every cell wraps its value in styled spans, every row carries icon buttons.
            let index = """
                <!doctype html><html><head><title>Accounts</title></head><body>
                <main class="mx-auto max-w-7xl px-4 sm:px-6 lg:px-8"><h1 class="text-2xl font-semibold text-gray-900">Accounts</h1>
                <table class="min-w-full divide-y divide-gray-300"><thead class="bg-gray-50"><tr>
                <th scope="col" class="py-3.5 pl-4 pr-3 text-left text-sm font-semibold text-gray-900">Name</th>
                <th scope="col" class="px-3 py-3.5 text-left text-sm font-semibold text-gray-900">Plan</th>
                <th scope="col" class="px-3 py-3.5 text-left text-sm font-semibold text-gray-900">MRR</th>
                <th scope="col" class="px-3 py-3.5 text-left text-sm font-semibold text-gray-900">Status</th>
                <th scope="col" class="relative py-3.5 pl-3 pr-4"><span class="sr-only">Actions</span></th></tr></thead>
                <tbody id="rows" class="divide-y divide-gray-200 bg-white"></tbody></table></main>
                <script>
                const icon = '<svg class="h-4 w-4 text-gray-400 group-hover:text-gray-600" viewBox="0 0 20 20" fill="currentColor" aria-hidden="true"><path fill-rule="evenodd" d="M4 13.5V16h2.5l7.373-7.373-2.5-2.5L4 13.5zM17.707 5.04a1 1 0 000-1.414l-2.333-2.333a1 1 0 00-1.414 0l-1.83 1.83 3.747 3.747 1.83-1.83z" clip-rule="evenodd"/></svg>';
                fetch('/api/accounts').then((r) => r.json()).then(({ accounts }) => {
                  document.getElementById('rows').innerHTML = accounts.map((a) => `
                    <tr class="group hover:bg-gray-50 transition-colors duration-150" data-row-id="${a.id}" data-testid="account-row">
                      <td class="whitespace-nowrap py-4 pl-4 pr-3 text-sm sm:pl-6"><div class="flex items-center gap-x-3"><div class="flex-none rounded-full bg-indigo-50 p-1 text-indigo-600"><span class="h-2 w-2 rounded-full bg-current block"></span></div><div class="min-w-0"><div class="truncate font-medium text-gray-900">${a.name}</div><div class="truncate text-xs text-gray-500">${a.email}</div></div></div></td>
                      <td class="whitespace-nowrap px-3 py-4 text-sm text-gray-500"><span class="inline-flex items-center rounded-md bg-gray-50 px-2 py-1 text-xs font-medium text-gray-600 ring-1 ring-inset ring-gray-500/10">${a.plan}</span><span class="ml-2 text-xs text-gray-400">${a.seats} seats</span></td>
                      <td class="whitespace-nowrap px-3 py-4 text-sm tabular-nums text-gray-700"><span class="font-mono">$${a.mrr}</span><span class="text-gray-400">/mo</span></td>
                      <td class="whitespace-nowrap px-3 py-4 text-sm"><span class="inline-flex items-center gap-x-1.5 rounded-full px-2 py-1 text-xs font-medium status-${a.status}"><svg class="h-1.5 w-1.5 fill-current" viewBox="0 0 6 6" aria-hidden="true"><circle cx="3" cy="3" r="3"/></svg>${a.status}</span></td>
                      <td class="relative whitespace-nowrap py-4 pl-3 pr-4 text-right text-sm font-medium sm:pr-6"><button type="button" class="group inline-flex items-center rounded-md p-1.5 text-indigo-600 hover:bg-indigo-50 hover:text-indigo-900 focus:outline-none focus-visible:ring-2 focus-visible:ring-indigo-500" aria-label="Edit ${a.name}">${icon}</button></td>
                    </tr>`).join('');
                  document.body.dataset.ready = '1';
                });
                </script></body></html>
                """
            let page = await TapPage(index: index, routes: ["/api/accounts": .init(body: api)])
            #expect(await page.waitFor("document.body.dataset.ready === '1'"))
            #expect(await page.eval("document.querySelectorAll('#rows tr').length") as? Int == 40)

            let rows = await page.waitForEntries { !$0.isEmpty }
            let snapshot = try #require(await page.snapshot())
            let fused = FusedPageObservation(snapshot: snapshot, networkEntries: rows)
            let summary = fused.fusionSummary()

            // Full structured payload: every row and field survives intact.
            #expect(rows.count == 1)
            let entry = try #require(rows.first)
            #expect(entry.redactedSecretCount == 0)
            #expect(!entry.bodyPreview.contains("[truncated]"))
            let decoded = try #require(
                try JSONSerialization.jsonObject(with: Data(entry.bodyPreview.utf8)) as? [String: Any])
            let decodedRows = try #require(decoded["accounts"] as? [[String: Any]])
            #expect(decodedRows.count == 40)
            for (got, want) in zip(decodedRows, accounts) {
                #expect(NSDictionary(dictionary: got).isEqual(to: want))
                #expect(summary.contains(want["email"] as! String))
            }
            #expect(snapshot.tree.contains("Edit Ada Lovelace"))

            let html = await page.eval("document.documentElement.outerHTML") as? String ?? ""
            let rawTokens = NetworkTapScript.estimateTokens(html)
            let fusedTokens = fused.estimatedTokens
            let ratio = Double(rawTokens) / Double(max(fusedTokens, 1))
            print(
                "NetworkTap SPA fusion: raw DOM ≈\(rawTokens) tokens (\(html.count) chars) vs fused ≈\(fusedTokens) tokens (\(summary.count) chars), \(String(format: "%.2f", ratio))x savings"
            )
            #expect(fusedTokens * 2 < rawTokens, "fused observation should cost under half the raw DOM")
        }
    }
#endif
