import Foundation
import OhmMemory
import Testing
@testable import OhmAgentRuntime

// MARK: - Test Doubles

private struct DriverError: Error, CustomStringConvertible {
    let description: String
}

/// An in-memory shop page: a search box, a search button, and results that appear after searching.
private actor FakeShopPage: SkillPageDriver {
    struct Element {
        var role: String
        var name: String
        var text: String = ""
    }

    var url = "https://www.shop.example.com/"
    var elements: [String: Element]
    var network: [(url: String, status: Int, body: String)] = []
    var filled: [String: String] = [:]
    var clicks: [String] = []
    private let searchButtonSelector: String

    /// `mutated` renames the search button's CSS class and accessible name, as a redesign would.
    init(mutated: Bool = false) {
        searchButtonSelector = mutated ? "button.search-v2" : "button.btn-search"
        elements = [
            "#search-box": Element(role: "searchbox", name: "Search products"),
            searchButtonSelector: Element(role: "button", name: mutated ? "Find" : "Search"),
        ]
    }

    private func resolve(_ selector: String, _ role: String?, _ name: String?) throws -> String {
        if elements[selector] != nil { return selector }
        if let role, let name,
            let match = elements.first(where: { $0.value.role == role && $0.value.name == name })
        {
            return match.key
        }
        throw DriverError(description: "no element matches \(selector)")
    }

    func click(selector: String, fallbackRole: String?, fallbackName: String?) async throws {
        let target = try resolve(selector, fallbackRole, fallbackName)
        clicks.append(target)
        guard target == searchButtonSelector else { return }
        let query = filled["#search-box", default: ""]
        url = "https://www.shop.example.com/search?q=\(query.replacingOccurrences(of: " ", with: "+"))"
        elements["#result-1"] = Element(role: "listitem", name: query, text: "\(query) — $12.99")
        elements["#result-1 .price"] = Element(role: "text", name: "price", text: "$12.99")
        network.append((url: "/api/search?q=\(query)", status: 200, body: #"{"count":1}"#))
    }

    func fill(selector: String, fallbackRole: String?, fallbackName: String?, value: String) async throws {
        filled[try resolve(selector, fallbackRole, fallbackName)] = value
    }

    func select(selector: String, fallbackRole: String?, fallbackName: String?, value: String) async throws {
        filled[try resolve(selector, fallbackRole, fallbackName)] = value
    }

    func waitForSelector(_ selector: String, timeoutMs: Int) async throws {
        guard elements[selector] != nil else { throw DriverError(description: "timed out waiting for \(selector)") }
    }

    func extractText(selector: String, fallbackRole: String?, fallbackName: String?) async throws -> String {
        elements[try resolve(selector, fallbackRole, fallbackName)]!.text
    }

    func readNetworkJSON(urlContains: String) async throws -> String {
        guard let hit = network.last(where: { $0.url.contains(urlContains) }) else {
            throw DriverError(description: "no response matching \(urlContains)")
        }
        return hit.body
    }

    func currentURL() async -> String { url }

    func checkPostCondition(_ condition: SkillPostCondition) async -> Bool {
        switch condition {
        case .urlContains(let fragment): url.contains(fragment)
        case .selectorExists(let selector): elements[selector] != nil
        case .textContains(let selector, let expected): elements[selector]?.text.contains(expected) ?? false
        case .networkStatusOK(let fragment):
            network.contains { $0.url.contains(fragment) && (200..<300).contains($0.status) }
        }
    }

    func captureRepairContext() async -> String {
        elements.sorted { $0.key < $1.key }
            .map { "\($0.key) [\($0.value.role) \"\($0.value.name)\"]" }
            .joined(separator: "\n")
    }
}

/// Records every healer invocation (each one stands for an LLM call).
private actor HealerLog {
    var calls: [(index: Int, error: String, context: String)] = []
    func record(_ index: Int, _ error: String, _ context: String) { calls.append((index, error, context)) }
}

// MARK: - Fixtures

/// The cold run as the agent actually performed it: 9 recorded events, including retries and a failed guess.
private let coldTrace: [CompiledSkillTraceStep] = [
    .init(action: .waitForSelector, selector: "#search-box", timeoutMs: 3_000),
    .init(action: .waitForSelector, selector: "#search-box", timeoutMs: 8_000),
    .init(action: .fill, selector: "#search-box", role: "searchbox", name: "Search products", value: "usb c",
          parameterName: "query"),
    .init(action: .fill, selector: "#search-box", value: "USB-C cable", parameterName: " query "),
    .init(action: .click, selector: "button.btn-search", role: "button", name: "Search"),
    .init(action: .extractText, selector: ".result .price", outputKey: "price", succeeded: false),
    .init(action: .extractText, selector: "#result-1 .price", outputKey: "price"),
    .init(action: .extractText, selector: "#result-1 .price", outputKey: "price"),
    .init(action: .readNetworkJSON, selector: "/api/search", outputKey: "searchJSON"),
]

private let postConditions: [SkillPostCondition] = [
    .urlContains("/search?q="),
    .selectorExists("#result-1"),
    .textContains(selector: "#result-1 .price", expected: "$"),
    .networkStatusOK(urlContains: "/api/search"),
]

private func distilledSkill(postConditions: [SkillPostCondition] = postConditions) -> CompiledSiteSkill {
    CompiledSkillDistiller.distill(
        name: "Search shop price", domain: "https://www.shop.example.com",
        intentSignature: "Find the price of a product on Shop", trace: coldTrace, postConditions: postConditions)
}

private func temporaryStoreURL() -> URL {
    FileManager.default.temporaryDirectory
        .appendingPathComponent("compiled-skills-\(UUID().uuidString)")
        .appendingPathComponent("skills.json")
}

/// A healer that maps the redesigned search button, the way an LLM would from the repair context.
private func searchButtonHealer(_ log: HealerLog) -> SkillSelfHealer {
    { skill, index, error, context in
        await log.record(index, error, context)
        guard context.contains("button.search-v2") else { return nil }
        var step = skill.steps[index]
        step.primarySelector = "button.search-v2"
        step.fallbackName = "Find"
        return step
    }
}

// MARK: - Tests

@Suite("Compiled site skills")
struct CompiledSkillRunnerTests {
    @Test("A 9-event cold trace distills to 5 clean steps and round-trips through the store")
    func distillAndPersist() async throws {
        let skill = distilledSkill()

        #expect(skill.domain == "shop.example.com")
        #expect(skill.intentSignature == "find the price of a product on shop")
        #expect(skill.steps.map(\.action) == [.waitForSelector, .fill, .click, .extractText, .readNetworkJSON])
        #expect(skill.steps.map(\.id) == ["waitForSelector-1", "fill-1", "click-1", "price", "searchJSON"])
        #expect(skill.steps[0].timeoutMs == 8_000)  // merged waits keep the longest timeout
        #expect(skill.steps[1].valueTemplate == "{{query}}")  // retyped fill kept once, value parameterized
        #expect(skill.steps[1].fallbackName == "Search products")  // fallback survives the merge
        #expect(skill.steps[2].fallbackRole == "button")
        #expect(skill.steps[3].primarySelector == "#result-1 .price")  // failed guess dropped
        #expect(skill.parameterNames == ["query"])
        #expect(skill.version == 1 && skill.healCount == 0 && skill.runCount == 0)

        let url = temporaryStoreURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        try await CompiledSkillStore(fileURL: url).save(skill)

        let reloaded = CompiledSkillStore(fileURL: url)
        #expect(try await reloaded.loadAll() == [skill])
        #expect(await reloaded.match(host: "shop.example.com", intent: "find the price of a product on shop") == skill)
        #expect(await reloaded.match(host: "m.shop.example.com", intent: "Find price of product on Shop!") == skill)
        #expect(await reloaded.match(host: "evilshop.example.com", intent: skill.intentSignature) == nil)
        #expect(await reloaded.match(host: "shop.example.com", intent: "cancel my subscription") == nil)

        let counted = try await reloaded.recordRunResult(id: skill.id, healed: false)
        #expect(counted?.runCount == 1 && counted?.version == 1)
        let healed = try await CompiledSkillStore(fileURL: url).recordRunResult(id: skill.id, healed: true)
        #expect(healed?.runCount == 2 && healed?.healCount == 1 && healed?.version == 2)
        #expect(try await CompiledSkillStore(fileURL: url).recordRunResult(id: UUID(), healed: false) == nil)
    }

    @Test("Run 2: compiled replay uses zero LLM calls, extracts values and passes post-conditions")
    func compiledRunIsDeterministic() async throws {
        let page = FakeShopPage()
        let log = HealerLog()

        let report = await CompiledSkillRunner.execute(
            distilledSkill(), params: ["query": "USB-C cable"], driver: page, healer: searchButtonHealer(log))

        #expect(report.succeeded, "\(report.failureReason ?? "")")
        #expect(report.failureReason == nil)
        #expect(report.llmCallsUsed == 0)
        #expect(await log.calls.isEmpty)
        #expect(report.healedStepIndices.isEmpty)
        #expect(report.elapsedMs < 50)
        #expect(report.extractedValues == ["price": "$12.99", "searchJSON": #"{"count":1}"#])
        #expect(await page.filled["#search-box"] == "USB-C cable")
        #expect(report.updatedSkill == distilledSkill().with(id: report.updatedSkill.id, createdAt: report.updatedSkill.createdAt))
    }

    @Test("Run 3 heals only the mutated step with one LLM call; Run 4 replays the healed skill with none")
    func mutatedDOMSelfHeals() async throws {
        let url = temporaryStoreURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let store = CompiledSkillStore(fileURL: url)
        let original = distilledSkill()
        try await store.save(original)
        let clickIndex = try #require(original.steps.firstIndex { $0.action == .click })

        // Run 3: the site renamed its search button's class and accessible name.
        let log = HealerLog()
        let run3 = await CompiledSkillRunner.execute(
            original, params: ["query": "USB-C cable"], driver: FakeShopPage(mutated: true),
            healer: searchButtonHealer(log))

        #expect(run3.succeeded, "\(run3.failureReason ?? "")")
        #expect(run3.llmCallsUsed == 1)
        #expect(run3.healedStepIndices == [clickIndex])
        let calls = await log.calls
        #expect(calls.count == 1)
        #expect(calls.first?.index == clickIndex)
        #expect(calls.first?.error.contains("button.btn-search") == true)
        #expect(calls.first?.context.contains("button.search-v2") == true)
        #expect(run3.extractedValues["price"] == "$12.99")

        let healed = run3.updatedSkill
        #expect(healed.version == 2 && healed.healCount == 1)
        #expect(healed.steps[clickIndex].primarySelector == "button.search-v2")
        #expect(healed.steps[clickIndex].id == original.steps[clickIndex].id)
        for i in original.steps.indices where i != clickIndex {
            #expect(healed.steps[i] == original.steps[i], "step \(i) must stay untouched")
        }
        try await store.save(healed)
        try await store.recordRunResult(id: healed.id, healed: false)

        // Run 4: a fresh store reload replays the healed skill on the mutated site without any LLM.
        let reloaded = try #require(
            await CompiledSkillStore(fileURL: url).match(host: "shop.example.com", intent: "price of a product on shop"))
        #expect(reloaded.version == 2 && reloaded.healCount == 1 && reloaded.runCount == 1)
        let run4Log = HealerLog()
        let run4 = await CompiledSkillRunner.execute(
            reloaded, params: ["query": "HDMI adapter"], driver: FakeShopPage(mutated: true),
            healer: searchButtonHealer(run4Log))

        #expect(run4.succeeded, "\(run4.failureReason ?? "")")
        #expect(run4.llmCallsUsed == 0)
        #expect(run4.healedStepIndices.isEmpty)
        #expect(await run4Log.calls.isEmpty)
        #expect(run4.updatedSkill.version == 2)
        #expect(run4.elapsedMs < 50)

        print(
            String(
                format: "OHM_BENCH_SKILLS_JSON:{\"cold_llm_calls\":9,\"compiled_llm_calls\":%d,\"self_heal_llm_calls\":%d,\"compiled_ms\":%.3f,\"self_heal_ms\":%.3f}",
                run4.llmCallsUsed,
                run3.llmCallsUsed,
                run4.elapsedMs,
                run3.elapsedMs
            )
        )
    }

    @Test("A failed post-condition marks the run failed with a reason naming the condition")
    func failedPostCondition() async throws {
        let skill = distilledSkill(postConditions: [
            .urlContains("/search"),
            .textContains(selector: "#result-1 .price", expected: "€"),
            .selectorExists("#checkout"),
        ])

        let report = await CompiledSkillRunner.execute(skill, params: ["query": "USB-C cable"], driver: FakeShopPage())

        #expect(!report.succeeded)
        #expect(report.llmCallsUsed == 0)
        let reason = try #require(report.failureReason)
        #expect(reason.hasPrefix("Post-condition failed"))
        #expect(reason.contains(##"textContains("#result-1 .price", "€")"##))
        #expect(reason.contains(##"selectorExists("#checkout")"##))
        #expect(!reason.contains("urlContains"))
        #expect(report.extractedValues["price"] == "$12.99")
    }

    @Test("A missing parameter fails fast without spending an LLM call")
    func missingParameterSkipsHealer() async {
        let log = HealerLog()
        let report = await CompiledSkillRunner.execute(
            distilledSkill(), params: [:], driver: FakeShopPage(), healer: searchButtonHealer(log))

        #expect(!report.succeeded)
        #expect(report.llmCallsUsed == 0)
        #expect(await log.calls.isEmpty)
        #expect(report.failureReason?.contains(#"missing parameter "query""#) == true)
    }

    @Test("A healer that cannot repair stops the run after exactly one LLM call")
    func unrepairableStepStops() async {
        let log = HealerLog()
        let giveUp: SkillSelfHealer = { _, index, error, context in
            await log.record(index, error, context)
            return nil
        }
        let report = await CompiledSkillRunner.execute(
            distilledSkill(), params: ["query": "x"], driver: FakeShopPage(mutated: true), healer: giveUp)

        #expect(!report.succeeded)
        #expect(report.llmCallsUsed == 1)
        #expect(report.healedStepIndices.isEmpty)
        #expect(report.updatedSkill.version == 1)
        #expect(report.failureReason?.contains("no repair") == true)
        #expect(report.extractedValues.isEmpty)  // nothing after the broken click ran
    }

    @Test("Role/name fallback survives a CSS-only rename with zero LLM calls")
    func accessibleFallbackAvoidsHealing() async {
        var skill = distilledSkill()
        let clickIndex = skill.steps.firstIndex { $0.action == .click }!
        skill.steps[clickIndex].primarySelector = "button.old-class"  // class gone, accessible name unchanged

        let report = await CompiledSkillRunner.execute(skill, params: ["query": "x"], driver: FakeShopPage())

        #expect(report.succeeded)
        #expect(report.llmCallsUsed == 0)
    }

    @Test("Template substitution is single-pass and leaves malformed braces literal")
    func templateSubstitutionIsSafe() throws {
        let rendered = try CompiledSkillTemplate.render(
            "{{ query }} in {{city}} {{not valid}} {{open", params: ["query": "{{city}}", "city": "Boston"])
        #expect(rendered == "{{city}} in Boston {{not valid}} {{open")
        #expect(CompiledSkillTemplate.normalize("{{ a }}-{{b}}") == "{{a}}-{{b}}")
        #expect(throws: CompiledSkillTemplateError.missingParameter("zip")) {
            try CompiledSkillTemplate.render("{{zip}}", params: [:])
        }
    }
}

extension CompiledSiteSkill {
    fileprivate func with(id: UUID, createdAt: Date) -> CompiledSiteSkill {
        var copy = self
        copy.id = id
        copy.createdAt = createdAt
        copy.updatedAt = createdAt
        return copy
    }
}
