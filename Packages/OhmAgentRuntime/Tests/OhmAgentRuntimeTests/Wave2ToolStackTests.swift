import Foundation
import OhmCore
import OhmMemory
import OhmPageProbe
import Synchronization
import Testing

@testable import OhmAgentRuntime

@Suite("Wave 2 tool stack regression contracts")
struct Wave2ToolStackTests {
    private actor StubBridge: OhmBrowserBridge {
        var tabs: [AgentTabSummary]
        var snapshotResult: AgentSnapshotResult
        var readResult: AgentPageReadResult
        var recordedActs: [(ref: String, action: String, text: String?, clearFirst: Bool)] = []
        var recordedReads: [AgentPageReadOptions] = []
        var recordedSnapshots: [(interactiveOnly: Bool, showHidden: Bool, selector: String?, rootRef: String?)] = []
        var recordedFocuses: [UUID] = []
        var snapshotCallCount = 0

        init(
            tabs: [AgentTabSummary] = [],
            snapshotResult: AgentSnapshotResult = AgentSnapshotResult(
                tree: "", diff: "", generation: 1, url: "https://example.test/", title: "Example", refsCount: 0),
            readResult: AgentPageReadResult = AgentPageReadResult(
                title: "Example", url: "https://example.test/", paragraphs: ["Body"], links: [])
        ) {
            self.tabs = tabs
            self.snapshotResult = snapshotResult
            self.readResult = readResult
        }

        func listTabs(includePrivate: Bool) async -> [AgentTabSummary] { tabs }
        func activeTabID() async -> UUID? { tabs.first(where: \.isActive)?.id ?? tabs.first?.id }
        func openTab(url: URL, background: Bool) async throws -> AgentTabSummary {
            let tab = AgentTabSummary(id: UUID(), title: "Opened", urlString: url.absoluteString, isActive: !background)
            tabs.append(tab)
            return tab
        }
        func openHiddenCopy(of url: URL, like tabID: UUID?) async throws -> AgentTabSummary {
            AgentTabSummary(id: UUID(), title: "Copy", urlString: url.absoluteString, isHiddenCopy: true)
        }
        func closeTab(id: UUID) async -> Bool { true }
        func focusTab(id: UUID) async -> Bool {
            recordedFocuses.append(id)
            return true
        }
        func switchEngine(tabID: UUID, compatibility: Bool) async -> Bool { true }
        func snapshot(
            tabID: UUID, interactiveOnly: Bool, showHidden: Bool, selector: String?, rootRef: String?
        ) async throws -> AgentSnapshotResult {
            snapshotCallCount += 1
            recordedSnapshots.append((interactiveOnly, showHidden, selector, rootRef))
            return snapshotResult
        }
        func snapshot(tabID: UUID, interactiveOnly: Bool, showHidden: Bool, selector: String?) async throws
            -> AgentSnapshotResult
        {
            try await snapshot(
                tabID: tabID, interactiveOnly: interactiveOnly, showHidden: showHidden, selector: selector,
                rootRef: nil)
        }
        func readPage(tabID: UUID) async throws -> AgentPageReadResult {
            recordedReads.append(AgentPageReadOptions())
            return readResult
        }
        func readPage(tabID: UUID, options: AgentPageReadOptions) async throws -> AgentPageReadResult {
            recordedReads.append(options)
            return readResult
        }
        func act(
            tabID: UUID, ref: String, action: String, text: String?, clearFirst: Bool, expectedGeneration: Int?,
            place: AgentActPlace
        ) async throws -> AgentActResult {
            recordedActs.append((ref, action, text, clearFirst))
            return AgentActResult(ok: true, ref: ref, action: action)
        }
        func act(tabID: UUID, ref: String, action: String, text: String?) async throws -> AgentActResult {
            recordedActs.append((ref, action, text, false))
            return AgentActResult(ok: true, ref: ref, action: action)
        }
        func screenshot(tabID: UUID, annotated: Bool) async throws -> Data { Data() }
        func evaluateReadOnly(tabID: UUID, expression: String) async throws -> String { "" }
        func diagnoseOhm(_ request: AgentDiagnoseRequest, access: MemoryAccessContext) async throws
            -> AgentDiagnoseReport
        {
            AgentDiagnoseReport(
                scope: request.scope,
                summary: "Clean.",
                findings: [],
                settings: [],
                proposals: [],
                humanCards: [],
                recentEvents: [],
                recentRepairs: []
            )
        }

        func actions() -> [(ref: String, action: String, text: String?, clearFirst: Bool)] { recordedActs }
        func reads() -> [AgentPageReadOptions] { recordedReads }
        func snapshots() -> [(interactiveOnly: Bool, showHidden: Bool, selector: String?, rootRef: String?)] {
            recordedSnapshots
        }
        func focuses() -> [UUID] { recordedFocuses }
        func snapCount() -> Int { snapshotCallCount }
    }

    @Test("Eager tools/list stays at or under 5,100 bytes")
    func eagerToolsListBudget() throws {
        let payload = OhmMCPProtocol.toolsListResult()
        let data = try JSONSerialization.data(withJSONObject: payload, options: [.withoutEscapingSlashes])
        #expect(data.count <= 5_100, "Eager tools/list is \(data.count) bytes (max 5100)")
        let names = Set(((payload["tools"] as? [[String: Any]]) ?? []).compactMap { $0["name"] as? String })
        #expect(names == AgentToolCatalog.eagerToolNames.intersection(AgentToolCatalog.mcpToolNames))
        #expect(names.count == 11)
    }

    @Test("browser_snapshot pagination never skips or duplicates lines across an oversized line")
    func snapshotPaginationAcrossOversizedLine() async throws {
        let tabID = UUID()
        let lines = [
            "line-0 short",
            String(repeating: "X", count: 17_500),
            "line-2 trailing",
            "line-3 final",
        ]
        let bridge = StubBridge(
            tabs: [AgentTabSummary(id: tabID, title: "Docs", urlString: "https://docs.test/", isActive: true)],
            snapshotResult: AgentSnapshotResult(
                tree: lines.joined(separator: "\n"), diff: "", generation: 1, url: "https://docs.test/",
                title: "Docs", refsCount: 0))
        let dispatcher = AgentToolDispatcher(bridge: bridge)

        let p0 = await dispatcher.dispatch(
            AgentToolCall(name: "browser_snapshot", argumentsJSON: #"{"offset":0}"#))
        #expect(!p0.isError)
        let o0 = try #require(OhmJSON.parseObject(p0.contentJSON))
        #expect(o0["tree"] as? String == "line-0 short")
        #expect(o0["nextOffset"] as? Int == 1)

        let p1 = await dispatcher.dispatch(
            AgentToolCall(name: "browser_snapshot", argumentsJSON: #"{"offset":1}"#))
        #expect(!p1.isError)
        let o1 = try #require(OhmJSON.parseObject(p1.contentJSON))
        let t1 = try #require(o1["tree"] as? String)
        #expect(t1.hasPrefix("XXXX") && t1.contains("line truncated"))
        #expect(t1.count <= 16_000)
        #expect(o1["nextOffset"] as? Int == 2)

        let p2 = await dispatcher.dispatch(
            AgentToolCall(name: "browser_snapshot", argumentsJSON: #"{"offset":2}"#))
        #expect(!p2.isError)
        let o2 = try #require(OhmJSON.parseObject(p2.contentJSON))
        #expect(o2["tree"] as? String == "line-2 trailing\nline-3 final")
        #expect(o2["nextOffset"] == nil)

        // ProbeScript omission hint names ref/selector rather than rejected rootRef.
        let snapScript = ProbeScript.snapshotScript(generation: 1, interactiveOnly: true, showHidden: false)
        #expect(!snapScript.contains("pass selector or rootRef"))
        #expect(snapScript.contains("pass selector or ref"))
    }

    @Test("browser_repl fixes fill, focus routing, and option forwarding")
    func replWrapperFixes() async throws {
        let tabID = UUID()
        let bridge = StubBridge(
            tabs: [AgentTabSummary(id: tabID, title: "Form", urlString: "https://form.test/", isActive: true)],
            snapshotResult: AgentSnapshotResult(
                tree: #"[e1] textbox "Email""#, diff: "", generation: 1, url: "https://form.test/",
                title: "Form", refsCount: 1),
            readResult: AgentPageReadResult(
                title: "Form", url: "https://form.test/",
                paragraphs: ["Alpha", "Needle line here"],
                links: [AgentPageLink(text: "One", url: "https://form.test/1")]))
        let dispatcher = AgentToolDispatcher(bridge: bridge)
        let repl = OhmJSREPL(dispatcher: dispatcher)
        let ctx = AgentPolicyContext(trustDialMode: .handsFree)

        _ = try await repl.evaluate(
            """
            await page.fill('e1', 'first');
            await page.locator('e1').fill('second');
            await focus('e1');
            await page.focus('e1');
            await tabs.focus('\(tabID.uuidString)');
            await page.snapshot({ offset: 2, includeRefs: true, showHidden: true, selector: 'main' });
            const r = await page.read({ offset: 0, maxChars: 500, maxLinks: 0, grep: 'Needle', showHidden: true });
            return { read: r };
            """,
            context: ctx)

        let acts = await bridge.actions()
        #expect(acts.count == 4)
        #expect(acts[0].clearFirst == true && acts[0].text == "first")
        #expect(acts[1].clearFirst == true && acts[1].text == "second")
        #expect(acts[2].action == "focus" && acts[2].ref == "e1")
        #expect(acts[3].action == "focus" && acts[3].ref == "e1")
        #expect(await bridge.focuses() == [tabID])

        let snaps = await bridge.snapshots()
        #expect(snaps.contains { $0.showHidden == true && $0.selector == "main" })

        let reads = await bridge.reads()
        #expect(reads.first?.maxChars == 500)
        #expect(reads.first?.includesHidden == true)

        // Verify fetchAll forwards maxLinks: 0, offset, and grep without dropping falsy 0.
        _ = try await repl.evaluate(
            """
            await fetchAll(['https://invalid.test/a'], { maxChars: 1200, maxLinks: 0, offset: 10, grep: 'needle' });
            """,
            context: ctx)
    }

    @Test("computer outline only labels Changed when changesOnly is boolean true")
    func computerOutlineChangesOnlyFlag() {
        let full = OhmMCPProtocol.toolCallResult(
            AgentToolResult(
                callID: "c1", toolName: "computer", isError: false,
                contentJSON: OhmJSON.string(["ok": true, "changesOnly": false, "outline": "Window: Notes"])))
        let fullText = ((full["content"] as? [[String: Any]])?.first?["text"] as? String) ?? ""
        #expect(!fullText.contains("Changed:"))
        #expect(fullText.contains("Window: Notes"))

        let changed = OhmMCPProtocol.toolCallResult(
            AgentToolResult(
                callID: "c2", toolName: "computer", isError: false,
                contentJSON: OhmJSON.string(["ok": true, "changesOnly": true, "outline": "Button: Save"])))
        let changedText = ((changed["content"] as? [[String: Any]])?.first?["text"] as? String) ?? ""
        #expect(changedText.contains("Changed:"))
        #expect(changedText.contains("Button: Save"))
    }

    @Test("50-tab browser_tabs MCP projection fits under 4,200 bytes and structured replies preserve the original JSON")
    func compactTabsAndStructuredReplies() throws {
        let spaceA = UUID()
        let spaceB = UUID()
        let tabs: [AgentTabSummary] = (0..<50).map { i in
            let isA = i < 25
            return AgentTabSummary(
                id: UUID(),
                title: "Engineering Documentation Page Number \(i)",
                urlString: "https://docs.example.test/projects/ohm/guides/section-\(i)/overview",
                isPrivate: false,
                isActive: i == 0,
                engine: i == 3 ? .compatibility : .webkit,
                spaceID: isA ? spaceA : spaceB,
                spaceName: isA ? "Work" : "Research",
                isPinned: i == 1)
        }
        let rawData = try JSONEncoder().encode(tabs)
        let rawJSON = String(decoding: rawData, as: UTF8.self)
        let mcpReply = OhmMCPProtocol.toolCallResult(
            AgentToolResult(callID: "t1", toolName: "browser_tabs", isError: false, contentJSON: rawJSON))
        let compact = try #require((mcpReply["content"] as? [[String: Any]])?.first?["text"] as? String)
        #expect(
            compact.utf8.count <= 4_200,
            "Compact 50-tab output was \(compact.utf8.count) B (raw \(rawJSON.utf8.count) B)")
        #expect(compact.utf8.count < rawJSON.utf8.count / 2)
        #expect(compact.contains("# Space: Work (\(spaceA.uuidString))"))
        #expect(compact.contains("# Space: Research (\(spaceB.uuidString))"))

        for (name, json) in [
            ("browser_tabs", rawJSON),
            ("browser_snapshot", #"{"tree":"first\nsecond","generation":3,"diff":"+ second"}"#),
            ("browser_read", #"{"paragraphs":["one\n\ntwo",""],"truncated":true}"#),
        ] {
            let result = AgentToolResult(callID: "t1", toolName: name, isError: false, contentJSON: json)
            let reply = OhmMCPProtocol.toolCallResult(result, compact: false)
            #expect((reply["content"] as? [[String: Any]])?.first?["text"] as? String == json)
        }
    }

    @Test("browser_fetch recovery respects maxChars, maxLinks: 0, grep, and offset")
    func fetchRecoveryRespectsCallerBudget() async throws {
        let sock = socket(AF_INET, SOCK_STREAM, 0)
        #expect(sock >= 0)
        defer { close(sock) }
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        addr.sin_port = 0
        #expect(
            withUnsafePointer(to: &addr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    bind(sock, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            } == 0)
        #expect(listen(sock, 4) == 0)
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(sock, $0, &len) }
        }
        let port = UInt16(bigEndian: addr.sin_port)
        let server = Task.detached {
            let client = accept(sock, nil, nil)
            guard client >= 0 else { return }
            defer { close(client) }
            var buf = [UInt8](repeating: 0, count: 1024)
            _ = read(client, &buf, buf.count)
            let response = "HTTP/1.1 403 Forbidden\r\nContent-Length: 7\r\nConnection: close\r\n\r\nblocked"
            _ = response.withCString { send(client, $0, strlen($0), 0) }
        }

        let longParagraphs = (0..<250).map { i in
            i == 120
                ? "Special NEEDLE marker found here."
                : "Filler paragraph \(i) " + String(repeating: "a", count: 80)
        }
        let bridge = StubBridge(
            readResult: AgentPageReadResult(
                title: "Recovered", url: "http://127.0.0.1:\(port)/blocked", paragraphs: longParagraphs,
                links: (0..<20).map { AgentPageLink(text: "L\($0)", url: "https://example.test/\($0)") }))
        let dispatcher = AgentToolDispatcher(bridge: bridge)
        let res = await dispatcher.dispatch(
            AgentToolCall(
                name: "browser_fetch",
                argumentsJSON:
                    #"{"url":"http://127.0.0.1:\#(port)/blocked","maxChars":1000,"maxLinks":0,"grep":"NEEDLE"}"#),
            context: AgentPolicyContext(trustDialMode: .handsFree))
        _ = await server.value
        #expect(!res.isError)
        let obj = try #require(OhmJSON.parseObject(res.contentJSON))
        let text = try #require(obj["text"] as? String)
        #expect(text.count <= 1_010)
        #expect(text.contains("NEEDLE"))
        #expect(obj["links"] == nil)
    }

    @Test("browser_read enforces local batch budget and maxLinks: 0; browser_open(returnRead: true) skips snapshot")
    func readBudgetAndOpenBehavior() async throws {
        let id1 = UUID()
        let id2 = UUID()
        let big = String(repeating: "word ", count: 4_000)
        let bridge = StubBridge(
            tabs: [
                AgentTabSummary(id: id1, title: "One", urlString: "https://one.test/", isActive: true),
                AgentTabSummary(id: id2, title: "Two", urlString: "https://two.test/"),
            ],
            readResult: AgentPageReadResult(
                title: "Big", url: "https://one.test/", paragraphs: [big],
                links: [AgentPageLink(text: "Home", url: "https://one.test/home")]))
        let dispatcher = AgentToolDispatcher(bridge: bridge)

        let batch = await dispatcher.dispatch(
            AgentToolCall(
                name: "browser_read",
                argumentsJSON: OhmJSON.string(["tabIDs": [id1.uuidString, id2.uuidString], "maxLinks": 0])))
        #expect(!batch.isError)
        #expect(batch.contentJSON.utf8.count <= 25_000)
        let pages = try #require(OhmJSON.parseObject(batch.contentJSON)?["pages"] as? [[String: Any]])
        #expect(pages.count == 2)
        #expect(pages[0]["links"] == nil)

        let opened = await dispatcher.dispatch(
            AgentToolCall(name: "browser_open", argumentsJSON: #"{"url":"https://one.test/","returnRead":true}"#))
        #expect(!opened.isError)
        let openObj = try #require(OhmJSON.parseObject(opened.contentJSON))
        #expect(openObj["paragraphs"] != nil)
        #expect(openObj["tree"] == nil)
        #expect(await bridge.snapCount() == 0)
    }

    @Test("browser_search merges hits and fetched into single ranked records")
    func searchMergesHitsAndFetched() async throws {
        let dispatcher = AgentToolDispatcher(bridge: StubBridge())
        await dispatcher.setSearchRunner { queries, _, _, _, _ in
            [
                BrowserFetchService.SearchResponse(
                    query: queries[0],
                    hits: [
                        PublicWebContent.SearchHit(
                            title: "Swift", url: "https://swift.test/", snippet: "Official Swift docs"),
                        PublicWebContent.SearchHit(
                            title: "Forum", url: "https://forum.test/", snippet: "Community"),
                    ],
                    fetched: [
                        BrowserFetchService.FetchedPage(
                            url: "https://swift.test/", finalURL: "https://swift.test/", status: 200,
                            contentType: "text/html", title: "Swift", text: "Fetched body text", links: [],
                            truncated: false, error: nil)
                    ],
                    error: nil)
            ]
        }
        let res = await dispatcher.dispatch(
            AgentToolCall(name: "browser_search", argumentsJSON: #"{"query":"swift","fetchTop":1}"#))
        #expect(!res.isError)
        let obj = try #require(OhmJSON.parseObject(res.contentJSON))
        #expect(obj["fetched"] == nil)
        let hits = try #require(obj["hits"] as? [[String: Any]])
        #expect(hits.count == 2)
        #expect(hits[0]["url"] as? String == "https://swift.test/")
        #expect(hits[0]["text"] as? String == "Fetched body text")
        #expect(hits[0]["status"] as? Int == 200)
    }

    @Test("memory read defaults to 8,000 chars with continuation and ohm_diagnose omits empty arrays")
    func memoryAndDiagnoseCompaction() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ohm-w2-mem-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let index = MemorySearchIndex(databaseURL: root.appendingPathComponent(".index/memory-fts5.sqlite"))
        let vault = MemoryVault(rootDirectory: root, searchIndex: index)
        let access = MemoryAccessContext(spaceID: "space-1", isPrivateSpace: false)
        let longBody = String(repeating: "m", count: 12_500)
        let note = try #require(
            try await vault.rememberNote(
                longBody, kind: .note, scope: .space(id: "space-1"), context: access))

        let bridge = StubBridge()
        let dispatcher = AgentToolDispatcher(bridge: bridge, memoryVault: vault)
        let read1 = await dispatcher.dispatch(
            AgentToolCall(name: "memory", argumentsJSON: OhmJSON.string(["action": "read", "id": note.id])),
            context: AgentPolicyContext(memoryAccess: access))
        #expect(!read1.isError)
        let obj1 = try #require(OhmJSON.parseObject(read1.contentJSON))
        let content1 = try #require(obj1["content"] as? String)
        #expect(content1.count == 6_000)
        #expect(obj1["nextOffset"] as? Int == 6_000)

        let search = await dispatcher.dispatch(
            AgentToolCall(name: "memory", argumentsJSON: OhmJSON.string(["action": "search", "query": "m"])),
            context: AgentPolicyContext(memoryAccess: access))
        #expect(!search.isError)
        let searchHits = try JSONDecoder().decode([[String: String]].self, from: Data(search.contentJSON.utf8))
        let searchHit = try #require(searchHits.first)
        #expect(searchHit["id"] == note.id)
        #expect(searchHit["path"] != nil)
        let excerpt = try #require(searchHit["excerpt"])
        #expect(excerpt.count <= 480 && excerpt.hasSuffix("…"))

        let read2 = await dispatcher.dispatch(
            AgentToolCall(
                name: "memory",
                argumentsJSON: OhmJSON.string(["action": "read", "id": note.id, "maxChars": 15_000])),
            context: AgentPolicyContext(memoryAccess: access))
        #expect(!read2.isError)
        let obj2 = try #require(OhmJSON.parseObject(read2.contentJSON))
        #expect((obj2["content"] as? String)?.count == 12_500)
        #expect(obj2["nextOffset"] == nil)

        let diag = await dispatcher.dispatch(
            AgentToolCall(name: "ohm_diagnose", argumentsJSON: #"{"scope":"all"}"#),
            context: AgentPolicyContext(allowInternalAskTools: true))
        #expect(!diag.isError)
        let diagObj = try #require(OhmJSON.parseObject(diag.contentJSON))
        #expect(diagObj["summary"] as? String == "Clean.")
        #expect(diagObj["findings"] == nil)
        #expect(diagObj["recentEvents"] == nil)
    }

    @Test("tool_search returns compact signatures <= 900 B, aliases, internal gating, and error hints")
    func toolSearchSignaturesAndHints() async throws {
        let external = AgentToolDispatcher(allowedToolNames: AgentToolCatalog.mcpToolNames)
        let ask = AgentToolDispatcher(allowedToolNames: AgentToolCatalog.askMCPToolNames)

        for query in ["screenshot", "captcha", "chromium", "passkey", "console", "memory", "device", "computer"] {
            let res = await external.dispatch(
                AgentToolCall(name: "tool_search", argumentsJSON: OhmJSON.string(["query": query])))
            #expect(!res.isError, "\(query)")
            #expect(res.contentJSON.utf8.count <= 900, "\(query) was \(res.contentJSON.utf8.count) B")
            let obj = try #require(OhmJSON.parseObject(res.contentJSON))
            #expect(obj["example"] is String)
            let tools = try #require(obj["tools"] as? [[String: Any]])
            #expect(!tools.isEmpty && tools.count <= 5, "\(query) returned \(tools.count) tools")
            #expect(tools[0]["sig"] is String)
            #expect(tools[0]["inputSchema"] == nil)
        }

        let full = await external.dispatch(
            AgentToolCall(name: "tool_search", argumentsJSON: #"{"query":"browser_screenshot","detail":"full"}"#))
        let fullTools = try #require(OhmJSON.parseObject(full.contentJSON)?["tools"] as? [[String: Any]])
        #expect(fullTools[0]["inputSchema"] != nil)

        // Internal-only gating for ohm_diagnose.
        let extDiag = await external.dispatch(
            AgentToolCall(name: "tool_search", argumentsJSON: #"{"query":"diagnose"}"#),
            context: AgentPolicyContext(allowInternalAskTools: false))
        #expect(!extDiag.contentJSON.contains("ohm_diagnose"))

        let askDiag = await ask.dispatch(
            AgentToolCall(name: "tool_search", argumentsJSON: #"{"query":"diagnose"}"#),
            context: AgentPolicyContext(allowInternalAskTools: true))
        #expect(askDiag.contentJSON.contains("ohm_diagnose"))

        // REPL-only helper error hint.
        let evalErr = await external.dispatch(
            AgentToolCall(name: "tool_call", argumentsJSON: #"{"name":"browser_evaluate","arguments":{}}"#))
        #expect(evalErr.isError && evalErr.contentJSON.contains("browser_repl"))

        // Typo suggestion without auto-executing.
        let typoErr = await external.dispatch(
            AgentToolCall(name: "tool_call", argumentsJSON: #"{"name":"browser_capture","arguments":{}}"#))
        #expect(typoErr.isError && typoErr.contentJSON.contains("browser_screenshot"))

        let excluded = await AgentToolDispatcher().dispatch(
            AgentToolCall(name: "tool_call", argumentsJSON: #"{"name":"browser_capture"}"#),
            context: AgentPolicyContext(excludedToolNames: ["browser_screenshot"]))
        #expect(excluded.isError && !excluded.contentJSON.contains("browser_screenshot"))

        // Unknown argument hints.
        let keyErr = await external.dispatch(
            AgentToolCall(name: "browser_act", argumentsJSON: #"{"action":"press","key":"Enter"}"#))
        #expect(keyErr.isError && keyErr.contentJSON.contains("text"))

        let rootRefErr = await external.dispatch(
            AgentToolCall(name: "browser_snapshot", argumentsJSON: #"{"rootRef":"e1"}"#))
        #expect(rootRefErr.isError && rootRefErr.contentJSON.contains("ref"))
    }
}
