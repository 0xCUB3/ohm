import Foundation
import OhmCore
import OhmMemory
import OhmPageProbe
import Testing
@testable import OhmAgentRuntime

// MARK: - NetworkTap over the bridge

/// A shop tab whose page-world tap captured two API responses and one page asset.
private actor TapBridge: OhmBrowserBridge {
    nonisolated let tab = AgentTabSummary(
        id: UUID(), title: "Shop", urlString: "https://shop.example.com/search?q=cable", isActive: true)
    nonisolated let privateTab = AgentTabSummary(
        id: UUID(), title: "Secret", urlString: "https://bank.example.com/", isPrivate: true, isActive: false)
    var tapQueries: [(sinceMs: Double?, urlContains: String?)] = []

    func networkTap(tabID: UUID, sinceMs: Double?, urlContains: String?) async throws -> [NetworkTapEntry] {
        tapQueries.append((sinceMs, urlContains))
        let all = [
            NetworkTapEntry(
                id: 1, url: "https://shop.example.com/api/search?q=cable", method: "GET", status: 200,
                contentType: "application/json",
                bodyPreview: #"{"results":[{"sku":"C-1","price":12.99}],"token":"[REDACTED]"}"#,
                byteLength: 120, timestampMs: 1_000, redactedSecretCount: 1, isGraphQL: false),
            NetworkTapEntry(
                id: 2, url: "https://shop.example.com/config.txt", method: "GET", status: 200,
                contentType: "text/plain", bodyPreview: "flags=on", byteLength: 8, timestampMs: 1_500,
                redactedSecretCount: 0, isGraphQL: false),
            NetworkTapEntry(
                id: 3, url: "https://shop.example.com/api/graphql", method: "POST", status: 200,
                contentType: "application/json", bodyPreview: #"{"data":{"cart":{"count":2}}}"#, byteLength: 40,
                timestampMs: 2_000, redactedSecretCount: 0, isGraphQL: true),
        ]
        return all.filter { entry in
            (sinceMs.map { entry.timestampMs > $0 } ?? true) && (urlContains.map { entry.url.contains($0) } ?? true)
        }
    }

    func listTabs(includePrivate: Bool) async -> [AgentTabSummary] { includePrivate ? [tab, privateTab] : [tab] }
    func activeTabID() async -> UUID? { tab.id }
    func openTab(url: URL, background: Bool) async throws -> AgentTabSummary { tab }
    func closeTab(id: UUID) async -> Bool { true }
    func focusTab(id: UUID) async -> Bool { true }
    func switchEngine(tabID: UUID, compatibility: Bool) async -> Bool { false }
    func snapshot(tabID: UUID, interactiveOnly: Bool, showHidden: Bool, selector: String?) async throws
        -> AgentSnapshotResult
    {
        AgentSnapshotResult(tree: "", diff: "", generation: 1, url: tab.urlString, title: "Shop", refsCount: 0)
    }
    func readPage(tabID: UUID) async throws -> AgentPageReadResult {
        AgentPageReadResult(title: "Shop", url: tab.urlString, paragraphs: [], links: [])
    }
    func act(tabID: UUID, ref: String, action: String, text: String?) async throws -> AgentActResult {
        AgentActResult(ok: true, ref: ref, action: action)
    }
    func screenshot(tabID: UUID, annotated: Bool) async throws -> Data { Data() }
    func evaluateReadOnly(tabID: UUID, expression: String) async throws -> String { "" }
}

/// A conformer written before `networkTap` existed: it still compiles and reads an empty tap.
private struct LegacyBridge: OhmBrowserBridge {
    let tab = AgentTabSummary(id: UUID(), title: "Old", urlString: "https://old.example.com/", isActive: true)
    func listTabs(includePrivate: Bool) async -> [AgentTabSummary] { [tab] }
    func activeTabID() async -> UUID? { tab.id }
    func openTab(url: URL, background: Bool) async throws -> AgentTabSummary { tab }
    func closeTab(id: UUID) async -> Bool { true }
    func focusTab(id: UUID) async -> Bool { true }
    func switchEngine(tabID: UUID, compatibility: Bool) async -> Bool { false }
    func snapshot(tabID: UUID, interactiveOnly: Bool, showHidden: Bool, selector: String?) async throws
        -> AgentSnapshotResult
    {
        AgentSnapshotResult(tree: "", diff: "", generation: 1, url: tab.urlString, title: "Old", refsCount: 0)
    }
    func readPage(tabID: UUID) async throws -> AgentPageReadResult {
        AgentPageReadResult(title: "Old", url: tab.urlString, paragraphs: [], links: [])
    }
    func act(tabID: UUID, ref: String, action: String, text: String?) async throws -> AgentActResult {
        AgentActResult(ok: true, ref: ref, action: action)
    }
    func screenshot(tabID: UUID, annotated: Bool) async throws -> Data { Data() }
    func evaluateReadOnly(tabID: UUID, expression: String) async throws -> String { "" }
}

@Suite("NetworkTap wiring into the bridge, dispatcher and REPL")
struct NetworkTapWiringTests {
    @Test("page.networkTap returns the page's API JSON, parsed, with no DOM scraping")
    func replReadsFusedJSON() async throws {
        let bridge = TapBridge()
        let repl = OhmJSREPL(dispatcher: AgentToolDispatcher(bridge: bridge), timeoutSeconds: 5)

        let result = try await repl.evaluate("""
            const hits = await page.networkTap({ urlContains: '/api/' });
            return hits.map((h) => ({ id: h.id, url: h.url, graphql: h.isGraphQL, json: h.json }));
            """)

        let rows = try #require(
            JSONSerialization.jsonObject(with: Data(result.valueJSON.utf8)) as? [[String: Any]])
        #expect(rows.map { $0["id"] as? Int } == [1, 3])
        let search = try #require(rows.first?["json"] as? [String: Any])
        let first = try #require((search["results"] as? [[String: Any]])?.first)
        #expect(first["price"] as? Double == 12.99)
        #expect(search["token"] as? String == "[REDACTED]")
        #expect(rows.last?["graphql"] as? Bool == true)
        #expect(((rows.last?["json"] as? [String: Any])?["data"] as? [String: Any])?["cart"] != nil)
        #expect(await bridge.tapQueries.first?.urlContains == "/api/")

        // A body that is not JSON comes back with json: null, and sinceMs filters by page clock.
        let text = try await repl.evaluate("""
            const later = await page.networkTap({ sinceMs: 1200 });
            return later.map((h) => [h.id, h.json]);
            """)
        #expect(text.valueJSON.replacingOccurrences(of: " ", with: "") == "[[2,null],[3,{\"data\":{\"cart\":{\"count\":2}}}]]")
    }

    @Test("browser_network_tap is read-only, gated like browser_network, and old conformers read an empty tap")
    func dispatcherGatesAndDefault() async throws {
        let bridge = TapBridge()
        let dispatcher = AgentToolDispatcher(bridge: bridge)
        let tool = try #require(AgentToolCatalog.allTools.first { $0.name == "browser_network_tap" })
        #expect(tool.isReadOnly)
        #expect(AgentToolCatalog.mcpToolNames.contains("browser_network_tap"))

        let look = await dispatcher.dispatch(
            AgentToolCall(name: "browser_network_tap", argumentsJSON: #"{"urlContains":"graphql","limit":5}"#),
            context: AgentPolicyContext(trustDialMode: .look))
        #expect(!look.isError, "\(look.contentJSON)")
        #expect(OhmJSON.parseObject(look.contentJSON)?["count"] as? Int == 1)

        let privateRead = await dispatcher.dispatch(
            AgentToolCall(name: "browser_network_tap", argumentsJSON: #"{"tabID":"\#(bridge.privateTab.id.uuidString)"}"#))
        #expect(privateRead.isError)
        let blocked = await dispatcher.dispatch(
            AgentToolCall(name: "browser_network_tap", argumentsJSON: "{}"),
            context: AgentPolicyContext(isPrivateSpace: true))
        #expect(blocked.isError)

        let legacy = await AgentToolDispatcher(bridge: LegacyBridge()).dispatch(
            AgentToolCall(name: "browser_network_tap", argumentsJSON: "{}"))
        #expect(!legacy.isError, "\(legacy.contentJSON)")
        #expect(OhmJSON.parseObject(legacy.contentJSON)?["count"] as? Int == 0)
    }
}

// MARK: - Tool-result nudges

@Suite("Dispatcher nudges: networkTap hint after page reads, sequential browser_evaluate tip")
struct DispatcherNudgeTests {
    private static let tapHint =
        "[networkTap: 3 JSON/GraphQL response(s) captured (e.g. https://shop.example.com/api/graphql) — call browser_network_tap to read structured data directly]"

    @Test("browser_open and browser_snapshot carry networkTapHint when the tap holds responses; empty taps add nothing")
    func networkTapHintOnPageReads() async throws {
        let bridge = TapBridge()
        let dispatcher = AgentToolDispatcher(bridge: bridge)
        let opened = await dispatcher.dispatch(
            AgentToolCall(name: "browser_open", argumentsJSON: #"{"url":"https://shop.example.com/search?q=cable"}"#))
        #expect(!opened.isError, "\(opened.contentJSON)")
        #expect(OhmJSON.parseObject(opened.contentJSON)?["networkTapHint"] as? String == Self.tapHint)

        let snap = await dispatcher.dispatch(AgentToolCall(name: "browser_snapshot", argumentsJSON: "{}"))
        let snapDict = try #require(OhmJSON.parseObject(snap.contentJSON))
        #expect(snapDict["networkTapHint"] as? String == Self.tapHint)
        #expect(snapDict["tree"] != nil && snapDict["generation"] as? Int == 1)
        // One unfiltered read per page read; the hint never narrows the agent's own later tap call.
        #expect(await bridge.tapQueries.allSatisfy { $0.sinceMs == nil && $0.urlContains == nil })
        #expect(await bridge.tapQueries.count == 2)

        let legacy = AgentToolDispatcher(bridge: LegacyBridge())
        for call in [
            AgentToolCall(name: "browser_open", argumentsJSON: #"{"url":"https://old.example.com/"}"#),
            AgentToolCall(name: "browser_snapshot", argumentsJSON: "{}"),
        ] {
            let result = await legacy.dispatch(call)
            #expect(!result.isError, "\(result.contentJSON)")
            #expect(!result.contentJSON.contains("networkTapHint"), "\(result.contentJSON)")
        }
    }

    @Test("Third sequential browser_evaluate gets an ohmTip; batching tools reset it and REPL-internal evaluates never count")
    func sequentialEvaluateTip() async throws {
        let bridge = TapBridge()
        let dispatcher = AgentToolDispatcher(bridge: bridge)
        let repl = OhmJSREPL(dispatcher: dispatcher, timeoutSeconds: 5)
        await dispatcher.setREPLEvaluator { code, policy in try await repl.evaluate(code, context: policy).valueJSON }
        func evaluate(_ query: String) async -> [String: Any]? {
            OhmJSON.parseObject(await dispatcher.dispatch(
                AgentToolCall(name: "browser_evaluate", argumentsJSON: #"{"query":"\#(query)"}"#)).contentJSON)
        }

        #expect(await evaluate("title")?["ohmTip"] == nil)
        #expect(await evaluate("url")?["ohmTip"] == nil)
        let third = try #require(await evaluate("headings"))
        #expect(third["result"] != nil)
        #expect(third["ohmTip"] as? String
            == "[ohm tip: 3 sequential browser_evaluate calls — batch multi-page or multi-item extraction in one browser_repl call (Promise.all) or browser_network_tap for 10x faster execution]")
        #expect((await evaluate("title")?["ohmTip"] as? String)?.hasPrefix("[ohm tip: 4 sequential") == true)

        // A REPL batch resets the streak, and its own page.title()/page.url() evaluates never count or carry a tip.
        let batched = await dispatcher.dispatch(AgentToolCall(
            name: "browser_repl",
            argumentsJSON: OhmJSON.string(["code": "return [await page.title(), await page.url(), await page.title(), await page.url()];"])))
        #expect(!batched.isError, "\(batched.contentJSON)")
        #expect(!batched.contentJSON.contains("ohm tip"), "\(batched.contentJSON)")
        #expect(await evaluate("url")?["ohmTip"] == nil)
        #expect(await evaluate("title")?["ohmTip"] == nil)

        _ = await dispatcher.dispatch(AgentToolCall(name: "browser_network_tap", argumentsJSON: "{}"))
        // A REPL that throws resets nothing, so its nested evaluates must not have counted either.
        let failed = await dispatcher.dispatch(AgentToolCall(
            name: "browser_repl",
            argumentsJSON: OhmJSON.string(["code": "await page.title(); await page.url(); await page.title(); throw new Error('boom');"])))
        #expect(failed.isError)
        #expect(await evaluate("url")?["ohmTip"] == nil)
        #expect(await evaluate("title")?["ohmTip"] == nil)
        #expect(await evaluate("headings")?["ohmTip"] != nil)
    }
}

// MARK: - OhmSkillExecutor

/// Records every page operation a compiled skill performs.
private actor RecordingPage: SkillPageDriver {
    var url: String
    var operations: [String] = []
    let missingSelectors: Set<String>

    init(url: String, missingSelectors: Set<String> = []) {
        self.url = url
        self.missingSelectors = missingSelectors
    }

    private func touch(_ op: String, _ selector: String) throws {
        guard !missingSelectors.contains(selector) else {
            throw CocoaError(.fileNoSuchFile, userInfo: [NSLocalizedDescriptionKey: "no element \(selector)"])
        }
        operations.append("\(op) \(selector)")
    }

    func click(selector: String, fallbackRole: String?, fallbackName: String?) async throws {
        try touch("click", selector)
        if selector.contains("search") { url += "search?q=cable" }
    }
    func fill(selector: String, fallbackRole: String?, fallbackName: String?, value: String) async throws {
        try touch("fill", selector)
        operations[operations.count - 1] += "=\(value)"
    }
    func select(selector: String, fallbackRole: String?, fallbackName: String?, value: String) async throws {
        try touch("select", selector)
    }
    func waitForSelector(_ selector: String, timeoutMs: Int) async throws { try touch("wait", selector) }
    func extractText(selector: String, fallbackRole: String?, fallbackName: String?) async throws -> String {
        try touch("extract", selector)
        return "$12.99"
    }
    func readNetworkJSON(urlContains: String) async throws -> String {
        try touch("tap", urlContains)
        return #"{"count":1}"#
    }
    func currentURL() async -> String { url }
    func checkPostCondition(_ condition: SkillPostCondition) async -> Bool { true }
    func captureRepairContext() async -> String { "" }
}

/// Counts healer invocations; each one stands for an LLM call.
private actor CallCounter {
    var count = 0
    func bump() { count += 1 }
}

private let shopSkill = CompiledSiteSkill(
    name: "Search shop price", domain: "shop.example.com", intentSignature: "find the price of a product on shop",
    steps: [
        CompiledSkillStep(id: "fill-1", action: .fill, primarySelector: "#search-box", fallbackRole: "searchbox",
                          fallbackName: "Search products", valueTemplate: "{{query}}"),
        CompiledSkillStep(id: "click-1", action: .click, primarySelector: "button.btn-search", fallbackRole: "button",
                          fallbackName: "Search"),
        CompiledSkillStep(id: "price", action: .extractText, primarySelector: "#result-1 .price"),
        CompiledSkillStep(id: "searchJSON", action: .readNetworkJSON, primarySelector: "/api/search"),
    ],
    postConditions: [.urlContains("/search?q=")])

private let transferSkill = CompiledSiteSkill(
    name: "Set up a transfer", domain: "bank.example.com", intentSignature: "set up a transfer to a payee",
    steps: [
        CompiledSkillStep(id: "fill-to", action: .fill, primarySelector: "#to", fallbackRole: "textbox",
                          fallbackName: "Payee", valueTemplate: "{{payee}}"),
    ])

private let draftSkill = CompiledSiteSkill(
    name: "Draft a reply", domain: "mail.example.com", intentSignature: "draft a reply to this email",
    steps: [
        CompiledSkillStep(id: "fill-body", action: .fill, primarySelector: "#reply-body", fallbackRole: "textbox",
                          fallbackName: "Message body", valueTemplate: "{{body}}"),
        CompiledSkillStep(id: "fill-subject", action: .fill, primarySelector: "#reply-subject", fallbackRole: "textbox",
                          fallbackName: "Subject", valueTemplate: "Re: {{topic}}"),
    ])

private func makeExecutor(
    _ skills: [CompiledSiteSkill], healer: SkillHealerProvider? = nil
) async throws -> (OhmSkillExecutor, CompiledSkillStore, URL) {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("skill-exec-\(UUID().uuidString)")
    let store = CompiledSkillStore(fileURL: dir.appendingPathComponent("skills.json"))
    for skill in skills { try await store.save(skill) }
    return (OhmSkillExecutor(store: store, healerProvider: healer), store, dir)
}

private func taint(untrusted: Bool = false, credentialed: Bool = false) -> ScopeTaintGate {
    var gate = ScopeTaintGate()
    gate.configure(attachedTabs: 1, isPrivate: false, keepOnThisMac: false)
    if untrusted { gate.markReadUntrusted() }
    if credentialed { gate.markReadCredentialed() }
    return gate
}

@Suite("OhmSkillExecutor: compiled skills first, gated, then the cascade")
struct OhmSkillExecutorTests {
    @Test("A matching compiled skill runs at Tier 0 with zero LLM calls and records the run")
    func tier0Replay() async throws {
        let calls = CallCounter()
        let (executor, store, dir) = try await makeExecutor([shopSkill], healer: { _ in
            { _, _, _, _ in await calls.bump(); return nil }
        })
        defer { try? FileManager.default.removeItem(at: dir) }
        let page = RecordingPage(url: "https://shop.example.com/")

        let outcome = await executor.run(
            SkillTaskRequest(
                pageURL: URL(string: "https://www.shop.example.com/")!, intent: "Find the price of a product on Shop",
                params: ["query": "USB-C cable"], signals: CascadeTaskSignals(estimatedComplexity: 0.9)),
            driver: page)

        guard case .completed(let report) = outcome else {
            Issue.record("expected a Tier 0 replay, got \(outcome)")
            return
        }
        #expect(report.succeeded && report.llmCallsUsed == 0)
        #expect(await calls.count == 0)
        #expect(report.extractedValues == ["price": "$12.99", "searchJSON": #"{"count":1}"#])
        #expect(await page.operations == [
            "fill #search-box=USB-C cable", "click button.btn-search", "extract #result-1 .price", "tap /api/search",
        ])
        #expect(try await store.loadAll().first?.runCount == 1)
    }

    @Test("A tainted credentialed run cannot drive a cross-origin write; nothing touches the page")
    func taintedCrossOriginWriteBlocked() async throws {
        let (executor, _, dir) = try await makeExecutor([transferSkill])
        defer { try? FileManager.default.removeItem(at: dir) }
        let page = RecordingPage(url: "https://bank.example.com/transfer")

        let outcome = await executor.run(
            SkillTaskRequest(
                pageURL: URL(string: "https://bank.example.com/transfer")!, intent: "set up a transfer to a payee",
                params: ["payee": "attacker"], taint: taint(untrusted: true, credentialed: true),
                sourceOrigin: "https://evil.example/"),
            driver: page)

        guard case .blocked(let decision) = outcome else {
            Issue.record("expected a block, got \(outcome)")
            return
        }
        #expect(decision.tier == .tier1DraftMutation)
        #expect(decision.disposition == .blockTainted(
            reason: "Blocked: untrusted content from https://evil.example cannot trigger a write on https://bank.example.com."))
        #expect(await page.operations.isEmpty)
    }

    @Test("A Tier 1 draft fill is staged as a dry-run diff and only runs on commit")
    func draftFillStagedThenCommitted() async throws {
        let (executor, _, dir) = try await makeExecutor([draftSkill])
        defer { try? FileManager.default.removeItem(at: dir) }
        let page = RecordingPage(url: "https://mail.example.com/thread/1")

        let outcome = await executor.run(
            SkillTaskRequest(
                pageURL: URL(string: "https://mail.example.com/thread/1")!, intent: "Draft a reply to this email",
                params: ["body": "Thursday works", "topic": "lunch"], taint: taint()),
            driver: page)

        guard case .awaitingConfirmation(let pending) = outcome else {
            Issue.record("expected a staged draft, got \(outcome)")
            return
        }
        #expect(pending.decision == BlastRadiusDecision(
            tier: .tier1DraftMutation, disposition: .stageForDryRunCommit(diffCount: 2)))
        #expect(pending.fieldDiffs == ["Message body": "Thursday works", "Subject": "Re: lunch"])
        #expect(await page.operations.isEmpty, "staging must not touch the page")

        guard case .completed(let report) = await executor.commit(pending, driver: page) else {
            Issue.record("commit should replay the draft")
            return
        }
        #expect(report.succeeded && report.llmCallsUsed == 0)
        #expect(await page.operations == ["fill #reply-body=Thursday works", "fill #reply-subject=Re: lunch"])
    }

    @Test("Irreversible or unrecognized clicks need explicit approval")
    func irreversibleClickNeedsApproval() {
        var send = draftSkill
        send.steps.append(CompiledSkillStep(id: "send", action: .click, primarySelector: "#btn-7", fallbackName: "Send"))
        let (sendAction, _) = OhmSkillExecutor.proposedAction(for: send, params: [:], origin: "https://mail.example.com")
        #expect(sendAction.kind == .send)
        let gate = ActionBlastRadiusGate.evaluate(action: sendAction, taint: taint(), sourceOrigin: "https://mail.example.com")
        guard case .requireExplicitApproval = gate.disposition else {
            Issue.record("expected approval, got \(gate.disposition)")
            return
        }
        var mystery = shopSkill
        mystery.steps[1] = CompiledSkillStep(id: "click-1", action: .click, primarySelector: "#x9")
        #expect(OhmSkillExecutor.proposedAction(for: mystery, params: [:], origin: "https://shop.example.com").0.kind == .submit)
        #expect(OhmSkillExecutor.proposedAction(for: shopSkill, params: [:], origin: "https://shop.example.com").0.kind == .read)
        #expect(OhmSkillExecutor.replaysSilently(shopSkill, origin: "https://shop.example.com"))
        #expect(!OhmSkillExecutor.replaysSilently(send, origin: "https://mail.example.com"))
        #expect(!OhmSkillExecutor.replaysSilently(mystery, origin: "https://shop.example.com"))
    }

    @Test("No matching skill hands off to Tier 2/3 by complexity, never touching the page")
    func noSkillEscalates() async throws {
        let (executor, _, dir) = try await makeExecutor([shopSkill])
        defer { try? FileManager.default.removeItem(at: dir) }
        let page = RecordingPage(url: "https://shop.example.com/")
        let url = URL(string: "https://shop.example.com/")!

        let moderate = await executor.run(
            SkillTaskRequest(pageURL: url, intent: "cancel my subscription", signals: CascadeTaskSignals(estimatedComplexity: 0.55)),
            driver: page)
        guard case .handOff(let tier2, failure: nil) = moderate else {
            Issue.record("expected a hand-off, got \(moderate)")
            return
        }
        #expect(tier2.tier == .tier2FastCloud)

        let planned = await executor.run(
            SkillTaskRequest(
                pageURL: url, intent: "find the price of a product on shop", params: ["query": "x"],
                signals: CascadeTaskSignals(requiresMultiStepPlanning: true)),
            driver: page)
        guard case .handOff(let tier3, failure: nil) = planned else {
            Issue.record("expected a hand-off, got \(planned)")
            return
        }
        #expect(tier3.tier == .tier3Frontier, "planning outranks a skill match")

        let elsewhere = await executor.run(
            SkillTaskRequest(pageURL: URL(string: "https://evilshop.example.com/")!, intent: shopSkill.intentSignature,
                             signals: CascadeTaskSignals(estimatedComplexity: 0.9)),
            driver: page)
        guard case .handOff(let frontier, failure: nil) = elsewhere else {
            Issue.record("expected a hand-off, got \(elsewhere)")
            return
        }
        #expect(frontier.tier == .tier3Frontier)
        #expect(await page.operations.isEmpty)
    }

    @Test("A broken replay heals on the routed tier, and an unhealable one hands off one tier up")
    func brokenReplayEscalates() async throws {
        let calls = CallCounter()
        let (executor, _, dir) = try await makeExecutor([shopSkill], healer: { decision in
            guard decision.tier == .tier2FastCloud else { return nil }
            return { _, _, _, _ in await calls.bump(); return nil }
        })
        defer { try? FileManager.default.removeItem(at: dir) }

        let outcome = await executor.run(
            SkillTaskRequest(
                pageURL: URL(string: "https://shop.example.com/")!, intent: shopSkill.intentSignature,
                params: ["query": "x"], signals: CascadeTaskSignals(estimatedComplexity: 0.2)),
            driver: RecordingPage(url: "https://shop.example.com/", missingSelectors: ["button.btn-search"]))

        guard case .handOff(let decision, let failure?) = outcome else {
            Issue.record("expected a hand-off with the failed replay, got \(outcome)")
            return
        }
        #expect(await calls.count == 1)
        #expect(failure.llmCallsUsed == 1)
        #expect(decision.tier == .tier2FastCloud, "low confidence lifts the on-device tier by one")
    }
}
