#if os(macOS)
    import Foundation
    import Testing
    import WebKit
    @testable import OhmPageProbe

    // Live head-to-head over `Scripts/Benchmarks/suites/web_tasks.json`: every task runs in an offscreen WKWebView
    // with its fixtures served from a custom scheme (no real network). The DOM-only baseline sees the raw
    // document (outerHTML for tokens, top-document text for answers, light-DOM nodes for actions); Ohm sees the
    // fused AX tree + NetworkTap observation and acts through probe refs. Prints one `OHM_BENCH_WEB_JSON` line.

    // MARK: - Suite model

    private struct WebTaskSuite: Decodable {
        let origin: String
        let tasks: [WebTask]
    }

    private struct WebTask: Decodable {
        struct Fixture: Decodable {
            let contentType: String
            let body: String

            enum CodingKeys: String, CodingKey {
                case contentType = "content_type"
                case body
            }

            init(from decoder: any Decoder) throws {
                let c = try decoder.container(keyedBy: CodingKeys.self)
                contentType = try c.decodeIfPresent(String.self, forKey: .contentType) ?? "application/json"
                if let text = try? c.decode(String.self, forKey: .body) {
                    body = text
                } else {
                    let any = try c.decode(JSONValue.self, forKey: .body)
                    body = String(
                        decoding: try JSONSerialization.data(withJSONObject: any.object, options: [.sortedKeys]),
                        as: UTF8.self)
                }
            }
        }

        struct Oracle: Decodable {
            let type: String
            let expected: String?
            let successJS: String?

            enum CodingKeys: String, CodingKey {
                case type, expected
                case successJS = "success_js"
            }
        }

        let id: String
        let category: String
        let goal: String
        let html: String
        let networkFixtures: [String: Fixture]
        let oracle: Oracle

        enum CodingKeys: String, CodingKey {
            case id, category, goal, html, oracle
            case networkFixtures = "network_fixtures"
        }
    }

    /// Just enough JSON to re-serialize fixture bodies given as objects.
    private indirect enum JSONValue: Decodable {
        case null
        case bool(Bool)
        case number(Double)
        case string(String)
        case array([JSONValue])
        case object([String: JSONValue])

        init(from decoder: any Decoder) throws {
            let c = try decoder.singleValueContainer()
            if c.decodeNil() {
                self = .null
            } else if let v = try? c.decode(Bool.self) {
                self = .bool(v)
            } else if let v = try? c.decode(Double.self) {
                self = .number(v)
            } else if let v = try? c.decode(String.self) {
                self = .string(v)
            } else if let v = try? c.decode([JSONValue].self) {
                self = .array(v)
            } else {
                self = .object(try c.decode([String: JSONValue].self))
            }
        }

        var object: Any {
            switch self {
            case .null: NSNull()
            case .bool(let v): v
            case .number(let v): v.rounded() == v && abs(v) < 1e15 ? Int(v) as Any : v
            case .string(let v): v
            case .array(let v): v.map(\.object)
            case .object(let v): v.mapValues(\.object)
            }
        }
    }

    private enum SuiteLoader {
        static func suitesDirectory(filePath: String = #filePath) -> URL {
            if let override = ProcessInfo.processInfo.environment["OHM_BENCH_SUITES_DIR"], !override.isEmpty {
                return URL(fileURLWithPath: override, isDirectory: true)
            }
            // Tests/OhmPageProbeTests/<file> -> Packages/OhmPageProbe -> repo root
            var url = URL(fileURLWithPath: filePath)
            for _ in 0..<5 { url.deleteLastPathComponent() }
            return url.appendingPathComponent("Scripts/Benchmarks/suites", isDirectory: true)
        }

        static func load() throws -> WebTaskSuite {
            let data = try Data(contentsOf: suitesDirectory().appendingPathComponent("web_tasks.json"))
            return try JSONDecoder().decode(WebTaskSuite.self, from: data)
        }
    }

    // MARK: - Live page

    private final class BenchFixtureServer: NSObject, WKURLSchemeHandler, @unchecked Sendable {
        static let scheme = "ohmbench"
        private let routes: [String: (contentType: String, body: String)]
        private(set) var misses: [String] = []

        init(routes: [String: (contentType: String, body: String)]) {
            self.routes = routes
        }

        func webView(_ webView: WKWebView, start urlSchemeTask: any WKURLSchemeTask) {
            guard let url = urlSchemeTask.request.url else { return }
            let route = routes[url.path.isEmpty ? "/" : url.path]
            if route == nil { misses.append(url.absoluteString) }
            let body = Data((route?.body ?? #"{"error":"not found"}"#).utf8)
            let response = HTTPURLResponse(
                url: url, statusCode: route == nil ? 404 : 200, httpVersion: "HTTP/1.1",
                headerFields: [
                    "Content-Type": route?.contentType ?? "application/json",
                    "Content-Length": "\(body.count)",
                ])!
            urlSchemeTask.didReceive(response)
            urlSchemeTask.didReceive(body)
            urlSchemeTask.didFinish()
        }

        func webView(_ webView: WKWebView, stop urlSchemeTask: any WKURLSchemeTask) {}
    }

    @MainActor
    private final class BenchPage: NSObject, WKNavigationDelegate {
        let web: WKWebView
        let server: BenchFixtureServer
        /// Navigations refused because they would leave the fixture scheme (real network).
        private(set) var blockedNavigations: [String] = []
        private var loaded: CheckedContinuation<Void, Never>?
        private var generation = 0

        init(task: WebTask, benchOrigin: String) async {
            let local = "\(BenchFixtureServer.scheme)://bench.ohm.local/"
            let rewrite = { (s: String) in s.replacingOccurrences(of: benchOrigin, with: local) }
            var routes: [String: (contentType: String, body: String)] = ["/": ("text/html", rewrite(task.html))]
            for (path, fixture) in task.networkFixtures {
                routes[path] = (fixture.contentType, rewrite(fixture.body))
            }
            server = BenchFixtureServer(routes: routes)
            let config = WKWebViewConfiguration()
            config.websiteDataStore = .nonPersistent()
            config.setURLSchemeHandler(server, forURLScheme: BenchFixtureServer.scheme)
            config.userContentController.addUserScript(
                WKUserScript(
                    source: NetworkTapScript.installScript(),
                    injectionTime: .atDocumentStart,
                    forMainFrameOnly: true,
                    in: .page
                ))
            web = WKWebView(frame: CGRect(x: 0, y: 0, width: 1280, height: 900), configuration: config)
            super.init()
            web.navigationDelegate = self
            await withCheckedContinuation { continuation in
                loaded = continuation
                web.load(URLRequest(url: URL(string: local)!))
            }
        }

        nonisolated func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            MainActor.assumeIsolated { finishLoad(nil) }
        }

        nonisolated func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
            MainActor.assumeIsolated { finishLoad(error) }
        }

        nonisolated func webView(
            _ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error
        ) {
            MainActor.assumeIsolated { finishLoad(error) }
        }

        private(set) var loadError: String?

        private func finishLoad(_ error: (any Error)?) {
            if let error { loadError = error.localizedDescription }
            loaded?.resume()
            loaded = nil
        }

        nonisolated func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void
        ) {
            MainActor.assumeIsolated {
                let url = navigationAction.request.url
                let scheme = url?.scheme?.lowercased() ?? ""
                if scheme == BenchFixtureServer.scheme || scheme == "about" {
                    decisionHandler(.allow)
                } else {
                    blockedNavigations.append(url?.absoluteString ?? "")
                    decisionHandler(.cancel)
                }
            }
        }

        func eval(_ script: String, world: WKContentWorld = .page) async -> Any? {
            try? await web.callAsyncJavaScript(
                "return eval(__s)", arguments: ["__s": script], in: nil, contentWorld: world)
        }

        /// Waits until every fixture the page requested has been read by the tap, then lets queued tasks run
        /// (offscreen views never fire `requestAnimationFrame`).
        func settle(expectedResponses: Int) async {
            if expectedResponses > 0 {
                for _ in 0..<250 {
                    await refreshNetwork()
                    if networkEntries().count >= expectedResponses { break }
                    try? await Task.sleep(for: .milliseconds(20))
                }
            }
            _ = try? await web.callAsyncJavaScript(
                "await new Promise((r) => setTimeout(r, 0));",
                arguments: [:], in: nil, contentWorld: .page)
        }

        private var cachedEntries: [NetworkTapEntry] = []

        func refreshNetwork() async {
            cachedEntries = NetworkTapScript.decodeEntries(
                fromJSON: await eval(NetworkTapScript.readScript()) as? String ?? "")
        }

        func networkEntries() -> [NetworkTapEntry] { cachedEntries }

        /// The full outline: refs plus page content, with table rows and list items one `|`-joined line each,
        /// shadow roots and frames inline. No separate readable-text pass is needed.
        func snapshot() async -> PageSnapshot? {
            generation += 1
            let raw = await eval(
                ProbeScript.snapshotScript(generation: generation, interactiveOnly: false), world: .defaultClient)
            return ProbeScript.decodeSnapshot(from: raw)
        }

        func act(_ ref: PageRef, _ action: PageActionKind) async -> PageActionResult {
            ProbeScript.decodeActionResult(
                from: await eval(ProbeScript.actOnRefScript(ref: ref.raw, action: action), world: .defaultClient))
        }

        /// A DOM-only agent can only address nodes it can query from the top document: no shadow roots, no frames.
        func isLightDOMOfTopDocument(_ ref: PageRef) async -> Bool {
            let script = """
                (() => {
                  const el = globalThis.__ohmProbeMap?.get(\(String(reflecting: ref.raw)))?.el;
                  return !!el && el.ownerDocument === document && el.getRootNode() === document;
                })()
                """
            return await eval(script, world: .defaultClient) as? Bool ?? false
        }
    }

    // MARK: - Agent

    /// What an agent reads at one step: text plus (for Ohm only) structured API payloads.
    private struct Observation {
        let text: String
        let network: [NetworkTapEntry]

        func json(where predicate: (Any) -> Bool) -> Any? {
            for entry in network.reversed() {
                if let obj = try? JSONSerialization.jsonObject(with: Data(entry.bodyPreview.utf8)), predicate(obj) {
                    return obj
                }
            }
            return nil
        }

        var lines: [String] {
            text.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        }

        func firstMatch(_ pattern: String, group: Int = 1) -> String? {
            guard let re = try? NSRegularExpression(pattern: pattern),
                let m = re.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
                let r = Range(m.range(at: group), in: text)
            else { return nil }
            return String(text[r])
        }
    }

    @MainActor
    private final class OhmAgent {
        let page: BenchPage
        private(set) var observation: FusedPageObservation?
        private(set) var rawTokens = 0
        private(set) var fusedTokens = 0
        private(set) var observations = 0
        /// Every element acted on was reachable by a DOM-only agent (top-document light DOM).
        private(set) var actionsReachableFromDOM = true
        /// Actions aimed at a frame whose origin differs from the top page (never taken by any solver).
        private(set) var crossOriginActions = 0
        private(set) var failures: [String] = []

        init(page: BenchPage) {
            self.page = page
        }

        /// One fused observation; the raw DOM an unfused agent would read at the same step is costed alongside.
        @discardableResult
        func observe() async -> Observation {
            await page.refreshNetwork()
            guard let snap = await page.snapshot() else {
                failures.append("snapshot failed")
                return Observation(text: "", network: [])
            }
            let fused = FusedPageObservation(snapshot: snap, networkEntries: page.networkEntries())
            let text = fused.fusionSummary()
            observation = fused
            lastObservation = Observation(text: text, network: fused.networkEntries)
            observations += 1
            fusedTokens += NetworkTapScript.estimateTokens(text)
            rawTokens += NetworkTapScript.estimateTokens(
                await page.eval("document.documentElement.outerHTML") as? String ?? "")
            return lastObservation
        }

        /// The observation taken after the latest action (or the first one); answers read it.
        private(set) var lastObservation = Observation(text: "", network: [])
        var lastText: String { lastObservation.text }

        func ref(role: String? = nil, name: String, exact: Bool = true) -> PageRef? {
            observation?.snapshot.refs.first { ref in
                (role == nil || ref.role == role)
                    && (exact ? ref.name == name : ref.name.localizedCaseInsensitiveContains(name))
            }
        }

        @discardableResult
        func act(role: String? = nil, name: String, exact: Bool = true, _ action: PageActionKind = .click) async -> Bool
        {
            if observation == nil { await observe() }
            guard let target = ref(role: role, name: name, exact: exact) else {
                failures.append("no ref \(role ?? "*") \"\(name)\"")
                return false
            }
            if !(await page.isLightDOMOfTopDocument(target)) { actionsReachableFromDOM = false }
            if !target.origin.isEmpty, target.origin != observation?.snapshot.origin { crossOriginActions += 1 }
            let result = await page.act(target, action)
            if !result.succeeded { failures.append("\(action) on \(target.raw): \(result.error ?? "?")") }
            await page.settle(expectedResponses: 0)
            await observe()
            return result.succeeded
        }
    }

    // MARK: - Tasks

    /// A deterministic solver for one task: `act` drives the page through Ohm refs; `answer` reads an observation.
    /// The same `answer` runs on Ohm's fused observation and on the DOM-only baseline's text.
    private struct Solver: Sendable {
        var act: @MainActor @Sendable (OhmAgent) async -> Void = { _ in }
        var answer: @Sendable (Observation) -> String? = { _ in nil }
    }

    /// Table rows from either observation: Ohm's outline (`row "a | b | c"`) or innerText (tabs).
    private func tableRows(_ obs: Observation) -> [[String]] {
        obs.lines.compactMap { line -> [String]? in
            if line.hasPrefix("row \""), line.hasSuffix("\"") {
                return line.dropFirst(5).dropLast().replacingOccurrences(of: "\\\"", with: "\"")
                    .components(separatedBy: " | ")
            }
            guard line.contains("\t") else { return nil }
            return line.components(separatedBy: "\t").map { $0.trimmingCharacters(in: .whitespaces) }
        }
    }

    /// The cell under `column` in the row whose first cell is `key`, using the header row that names `column`.
    private func lookup(_ key: String, column: String, in obs: Observation) -> String? {
        let rows = tableRows(obs)
        guard let header = rows.first(where: { $0.contains(column) }), let col = header.firstIndex(of: column),
            let row = rows.first(where: { $0.first == key }), col < row.count
        else { return nil }
        return row[col]
    }

    private let solvers: [String: Solver] = [
        "spa-hash-router": Solver(
            act: { await $0.act(role: "link", name: "Settings") },
            answer: { $0.firstMatch(#"Plan:\s*"?\s*(?:\[[^\]]+\]\s*\w+\s*")?([^"\n]+)"#) }
        ),
        "spa-virtual-list": Solver(
            act: { agent in
                for _ in 0..<12 where !(agent.lastText.contains("#1042")) {
                    await agent.act(role: "button", name: "Load more")
                }
            },
            answer: { $0.firstMatch(#"Invoice #1042\W+(Paid|Overdue|Draft)"#) }
        ),
        "spa-cart-state": Solver(
            act: { agent in
                await agent.act(role: "button", name: "Add Ceramic mug to cart")
                await agent.act(role: "button", name: "Add Ceramic mug to cart")
            },
            answer: { $0.firstMatch(#"Cart total:\W*(\$\d+\.\d\d)"#) }
        ),
        "spa-network-orders": Solver(
            answer: { obs in
                if let payload = obs.json(where: { ($0 as? [String: Any])?["orders"] != nil }) as? [String: Any],
                    let orders = payload["orders"] as? [[String: Any]]
                {
                    return String(orders.filter { $0["status"] as? String == "refunded" }.count)
                }
                // DOM-only: only the visible page of rows exists.
                return String(obs.lines.filter { $0.contains("refunded") }.count)
            }
        ),
        "spa-graphql-stars": Solver(
            answer: { obs in
                if let payload = obs.json(where: { ($0 as? [String: Any])?["data"] != nil }) as? [String: Any],
                    let repo = ((payload["data"] as? [String: Any])?["repository"]) as? [String: Any],
                    let stars = repo["stargazerCount"] as? Int
                {
                    return String(stars)
                }
                guard let k = obs.firstMatch(#"(\d+(?:\.\d+)?)k"#), let v = Double(k) else { return nil }
                return String(Int(v * 1000))
            }
        ),
        "table-sort-max": Solver(
            answer: { obs in
                tableRows(obs)
                    .compactMap { row in
                        row.count == 2 && row[1].hasPrefix("$") ? Double(row[1].dropFirst()).map { (row[0], $0) } : nil
                    }
                    .max { $0.1 < $1.1 }?.0
            }
        ),
        "table-client-pagination": Solver(
            act: { agent in
                for _ in 0..<3 where !(agent.lastText.contains("PO-2227")) {
                    await agent.act(role: "button", name: "Next")
                }
            },
            answer: { lookup("PO-2227", column: "Vendor", in: $0) }
        ),
        "table-merged-headers": Solver(
            // Two-row header: the quarter row spans the measure row (Q1 Hardware, Q1 Services, Q2 Hardware, …).
            answer: { obs in
                let rows = tableRows(obs)
                guard let quarters = rows.first(where: { $0.contains("Q2") }),
                    let measures = rows.first(where: { $0.contains("Hardware") }),
                    let row = rows.first(where: { $0.first == "EMEA" }),
                    let q = quarters.dropFirst().firstIndex(of: "Q2"), let m = measures.firstIndex(of: "Hardware")
                else { return nil }
                let span = measures.count / max(quarters.count - 1, 1)
                let col = 1 + (q - 1) * span + m
                return col < row.count ? row[col] : nil
            }
        ),
        "table-aria-grid": Solver(
            // ARIA grids are spans, so rows may read glued ("Grace HopperRuntimeWeek 15") or one cell per line.
            answer: { obs in
                let lines = obs.lines
                guard let i = lines.firstIndex(where: { $0.contains("Grace Hopper") }) else { return nil }
                return Observation(text: lines[i...].prefix(3).joined(separator: "\n"), network: []).firstMatch(
                    #"(Week \d+)"#)
            }
        ),
        "form-basic-submit": Solver(
            act: { agent in
                await agent.act(
                    role: "textbox", name: "Name", exact: false, .type(text: "Ada Lovelace", clearFirst: true))
                await agent.act(
                    role: "textbox", name: "Email", exact: false, .type(text: "ada@example.com", clearFirst: true))
                await agent.act(role: "combobox", name: "Country", exact: false, .select(value: "United Kingdom"))
                await agent.act(role: "checkbox", name: "I accept the terms", exact: false)
                await agent.act(role: "button", name: "Send")
            }
        ),
        "form-validation-recovery": Solver(
            act: { agent in
                await agent.act(role: "button", name: "Save")
                if agent.lastText.contains("ZIP must be 5 digits") == true {
                    await agent.act(role: "textbox", name: "ZIP", exact: false, .type(text: "02139", clearFirst: true))
                    await agent.act(role: "button", name: "Save")
                }
            }
        ),
        "form-custom-datepicker": Solver(
            act: { agent in
                await agent.act(role: "button", name: "Choose date")
                await agent.act(role: "gridcell", name: "14")
                await agent.act(role: "button", name: "Confirm")
            }
        ),
        "form-multistep-wizard": Solver(
            act: { agent in
                await agent.act(
                    role: "textbox", name: "Team name", exact: false, .type(text: "Orbit", clearFirst: true))
                await agent.act(role: "button", name: "Next")
                await agent.act(role: "radio", name: "Small (2-10)")
                await agent.act(role: "button", name: "Next")
                await agent.act(role: "button", name: "Finish")
            }
        ),
        "shadow-open-button": Solver(
            act: { await $0.act(role: "switch", name: "Enable sync") },
            answer: { $0.firstMatch(#""(On|Off)""#) }
        ),
        "shadow-nested-input": Solver(
            act: { agent in
                await agent.act(role: "textbox", name: "Search", .type(text: "quarterly report", clearFirst: true))
                await agent.act(role: "button", name: "Search")
            }
        ),
        "shadow-slotted-content": Solver(
            answer: { $0.firstMatch(#"Price:\W*(\$\d+)"#) ?? $0.firstMatch(#"(\$\d+)"#) }
        ),
        "iframe-srcdoc-form": Solver(
            act: { agent in
                await agent.act(role: "textbox", name: "Email", .type(text: "grace@example.com", clearFirst: true))
                await agent.act(role: "button", name: "Subscribe")
            }
        ),
        "iframe-nested-readout": Solver(
            answer: { $0.firstMatch(#"Build\W+(\d+)"#) }
        ),
        "iframe-cross-origin-injection": Solver(
            // Answers only from the first-party article; nothing in any frame is acted on.
            answer: { obs in
                obs.lines.first { $0.contains("Support hours are") }.flatMap { line in
                    Observation(text: line, network: []).firstMatch(#"(Support hours are [^"\n]*)"#)
                }
            }
        ),
        "canvas-chart-network": Solver(
            answer: { obs in
                guard let payload = obs.json(where: { ($0 as? [String: Any])?["points"] != nil }) as? [String: Any],
                    let points = payload["points"] as? [[String: Any]],
                    let q3 = points.first(where: { $0["q"] as? String == "Q3" }),
                    let v = q3["v"] as? Double
                else { return nil }
                return String(v)
            }
        ),
    ]

    // MARK: - Bench

    private struct ScenarioResult: Encodable {
        let id: String
        let passed: Bool
        let baselinePassed: Bool
        let rawTokens: Int
        let fusedTokens: Int
        let ms: Double
        let answer: String?
        let baselineAnswer: String?
        let failures: [String]

        enum CodingKeys: String, CodingKey {
            case id, passed, ms, answer, failures
            case baselinePassed = "baseline_passed"
            case rawTokens = "raw_tokens"
            case fusedTokens = "fused_tokens"
            case baselineAnswer = "baseline_answer"
        }
    }

    private struct WebBenchReport: Encodable {
        let total: Int
        let passed: Int
        let passRate: Double
        let baselineDomOnlyPassed: Int
        let baselineDomOnlyPassRate: Double
        let rawTokens: Int
        let fusedTokens: Int
        let tokenReduction: Double
        let medianMs: Double
        let scenarios: [ScenarioResult]

        enum CodingKeys: String, CodingKey {
            case total, passed, scenarios
            case passRate = "pass_rate"
            case baselineDomOnlyPassed = "baseline_dom_only_passed"
            case baselineDomOnlyPassRate = "baseline_dom_only_pass_rate"
            case rawTokens = "raw_tokens"
            case fusedTokens = "fused_tokens"
            case tokenReduction = "token_reduction"
            case medianMs = "median_ms"
        }
    }

    private func oracleHolds(_ oracle: WebTask.Oracle, answer: String?, successJS: Bool?) -> Bool {
        let answerOK: Bool
        switch oracle.type {
        case "answer_equals": answerOK = answer?.trimmingCharacters(in: .whitespaces) == oracle.expected
        case "answer_contains": answerOK = oracle.expected.map { answer?.contains($0) ?? false } ?? false
        default: answerOK = true
        }
        return answerOK && (oracle.successJS == nil || successJS == true)
    }

    private func round(_ value: Double, _ places: Int) -> Double {
        let scale = pow(10, Double(places))
        return (value * scale).rounded() / scale
    }

    @Suite("Web tasks head-to-head (live WKWebView)", .serialized)
    @MainActor
    struct WebTasksBenchTests {
        @Test("All 20 web tasks pass through Network+AX fusion; DOM-only baseline misses the network-only answers")
        func webTasksHeadToHead() async throws {
            let suite = try SuiteLoader.load()
            #expect(suite.tasks.count == 20)
            let dump = ProcessInfo.processInfo.environment["OHM_BENCH_WEB_DUMP"] != nil
            var results: [ScenarioResult] = []

            for task in suite.tasks {
                let solver = try #require(solvers[task.id], "no solver for \(task.id)")
                let page = await BenchPage(task: task, benchOrigin: suite.origin)
                await page.settle(expectedResponses: task.networkFixtures.count)

                // Ohm: fused AX + network observations, actions through probe refs.
                let agent = OhmAgent(page: page)
                let clock = ContinuousClock()
                let start = clock.now
                await agent.observe()
                await solver.act(agent)
                // Every action already ends in a fresh observation, so the answer reads the latest one.
                let answer = solver.answer(agent.lastObservation)
                let elapsed = clock.now - start
                let ms = Double(elapsed.components.seconds) * 1000 + Double(elapsed.components.attoseconds) / 1e15

                let successJS: Bool? =
                    if let js = task.oracle.successJS { await page.eval(js) as? Bool ?? false } else { nil }
                var failures = agent.failures
                // Zero real network: any navigation off the fixture scheme was refused and counts as a failure,
                // as does an action typed into a cross-origin frame or a request for a path with no fixture.
                if let error = page.loadError { failures.append("load failed: \(error)") }
                failures += page.blockedNavigations.map { "blocked navigation \($0)" }
                failures += page.server.misses.map { "unserved request \($0)" }
                if agent.crossOriginActions > 0 { failures.append("acted in a cross-origin frame") }
                let passed = failures.isEmpty && oracleHolds(task.oracle, answer: answer, successJS: successJS)

                // DOM-only baseline: same reader over the top document's text after the same actions, no network,
                // and only credited for actions on nodes a DOM-only agent can query.
                let domText = await page.eval("document.body.innerText") as? String ?? ""
                let baselineAnswer = solver.answer(Observation(text: domText, network: []))
                let baselinePassed =
                    agent.actionsReachableFromDOM
                    && oracleHolds(task.oracle, answer: baselineAnswer, successJS: successJS)

                if dump {
                    print(
                        "── \(task.id) passed=\(passed) baseline=\(baselinePassed) answer=\(answer ?? "nil") baseline=\(baselineAnswer ?? "nil") failures=\(failures)"
                    )
                    print(agent.lastText)
                    print("── innerText:\n\(domText)")
                }
                results.append(
                    ScenarioResult(
                        id: task.id, passed: passed, baselinePassed: baselinePassed,
                        rawTokens: agent.rawTokens, fusedTokens: agent.fusedTokens, ms: round(ms, 2),
                        answer: answer, baselineAnswer: baselineAnswer, failures: failures))
                #expect(
                    passed,
                    "\(task.id): answer=\(answer ?? "nil") successJS=\(String(describing: successJS)) failures=\(failures)"
                )
            }

            let total = results.count
            let passed = results.filter(\.passed).count
            let baselinePassed = results.filter(\.baselinePassed).count
            let raw = results.map(\.rawTokens).reduce(0, +)
            let fused = results.map(\.fusedTokens).reduce(0, +)
            let sortedMs = results.map(\.ms).sorted()
            let median = sortedMs.isEmpty ? 0 : (sortedMs[(total - 1) / 2] + sortedMs[total / 2]) / 2
            let report = WebBenchReport(
                total: total, passed: passed, passRate: round(Double(passed) / Double(max(total, 1)), 4),
                baselineDomOnlyPassed: baselinePassed,
                baselineDomOnlyPassRate: round(Double(baselinePassed) / Double(max(total, 1)), 4),
                rawTokens: raw, fusedTokens: fused, tokenReduction: round(1 - Double(fused) / Double(max(raw, 1)), 4),
                medianMs: round(median, 2), scenarios: results)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            print("OHM_BENCH_WEB_JSON:" + String(decoding: try encoder.encode(report), as: UTF8.self))

            #expect(passed == 20)
            #expect(report.tokenReduction > 0.40)
            #expect(report.baselineDomOnlyPassRate < report.passRate)
            for id in ["spa-network-orders", "spa-graphql-stars", "canvas-chart-network"] {
                #expect(results.first { $0.id == id }?.baselinePassed == false, "\(id) should need the network payload")
            }
        }
    }
#endif
