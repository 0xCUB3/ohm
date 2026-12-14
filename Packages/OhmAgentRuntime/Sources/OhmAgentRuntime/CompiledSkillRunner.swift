import Foundation
import OhmMemory

/// The page operations a compiled skill needs. Selector-based methods should try `selector` first and fall back
/// to the accessible `fallbackRole` / `fallbackName` pair; they throw when neither resolves.
public protocol SkillPageDriver: Sendable {
    func click(selector: String, fallbackRole: String?, fallbackName: String?) async throws
    func fill(selector: String, fallbackRole: String?, fallbackName: String?, value: String) async throws
    func select(selector: String, fallbackRole: String?, fallbackName: String?, value: String) async throws
    func waitForSelector(_ selector: String, timeoutMs: Int) async throws
    func extractText(selector: String, fallbackRole: String?, fallbackName: String?) async throws -> String
    func readNetworkJSON(urlContains: String) async throws -> String
    func currentURL() async -> String
    func checkPostCondition(_ condition: SkillPostCondition) async -> Bool
    /// A compact description of the page (interactive elements, roles, names) for repairing a broken step.
    func captureRepairContext() async -> String
}

/// Repairs one broken step: `(skill, failedStepIndex, error, repairContext)` → replacement step, or nil to give up.
/// Each call is one LLM call.
public typealias SkillSelfHealer =
    @Sendable (CompiledSiteSkill, Int, String, String) async throws -> CompiledSkillStep?

public struct SkillExecutionReport: Sendable, Codable, Equatable {
    public var succeeded: Bool
    public var llmCallsUsed: Int
    public var healedStepIndices: [Int]
    public var elapsedMs: Double
    /// Results of `extractText` / `readNetworkJSON` steps, keyed by step id.
    public var extractedValues: [String: String]
    /// The skill with verified heals applied (`version` +1, `healCount` += healed steps). Persist it.
    public var updatedSkill: CompiledSiteSkill
    public var failureReason: String?

    public init(
        succeeded: Bool, llmCallsUsed: Int, healedStepIndices: [Int], elapsedMs: Double,
        extractedValues: [String: String], updatedSkill: CompiledSiteSkill, failureReason: String?
    ) {
        self.succeeded = succeeded
        self.llmCallsUsed = llmCallsUsed
        self.healedStepIndices = healedStepIndices
        self.elapsedMs = elapsedMs
        self.extractedValues = extractedValues
        self.updatedSkill = updatedSkill
        self.failureReason = failureReason
    }
}

/// Replays a compiled skill deterministically. Only a failing step reaches the healer, once, and its
/// replacement is retried immediately; the run stops if the repaired step fails too.
public enum CompiledSkillRunner {
    public static func execute(
        _ skill: CompiledSiteSkill, params: [String: String], driver: any SkillPageDriver,
        healer: SkillSelfHealer? = nil
    ) async -> SkillExecutionReport {
        let start = ContinuousClock.now
        var current = skill
        var llmCalls = 0
        var healed: [Int] = []
        var extracted: [String: String] = [:]

        func report(_ failure: String?) -> SkillExecutionReport {
            if !healed.isEmpty {
                current.version += 1
                current.healCount += healed.count
                current.updatedAt = Date()
            }
            let elapsed = ContinuousClock.now - start
            return SkillExecutionReport(
                succeeded: failure == nil, llmCallsUsed: llmCalls, healedStepIndices: healed,
                elapsedMs: Double(elapsed.components.seconds) * 1_000
                    + Double(elapsed.components.attoseconds) / 1e15,
                extractedValues: extracted, updatedSkill: current, failureReason: failure)
        }

        for index in current.steps.indices {
            let step = current.steps[index]
            do {
                try await perform(step, params: params, driver: driver, into: &extracted)
                continue
            } catch let error as CompiledSkillTemplateError {
                // A missing parameter is the caller's fault, not a site change: never spend an LLM call on it.
                return report("Step \(index) (\(step.id)): \(error)")
            } catch {
                guard let healer else {
                    return report("Step \(index) (\(step.id)) failed: \(error)")
                }
                let context = await driver.captureRepairContext()
                llmCalls += 1
                let replacement: CompiledSkillStep?
                do {
                    replacement = try await healer(current, index, String(describing: error), context)
                } catch {
                    return report("Step \(index) (\(step.id)) failed and the healer errored: \(error)")
                }
                guard var repaired = replacement else {
                    return report("Step \(index) (\(step.id)) failed and the healer found no repair: \(error)")
                }
                repaired.id = step.id  // keep extracted-value keys stable across heals
                do {
                    try await perform(repaired, params: params, driver: driver, into: &extracted)
                } catch {
                    return report("Step \(index) (\(step.id)) still failed after healing: \(error)")
                }
                current.steps[index] = repaired
                healed.append(index)
            }
        }

        var failed: [String] = []
        for condition in current.postConditions {
            let holds: Bool
            if case .urlContains(let fragment) = condition {
                holds = await driver.currentURL().contains(fragment)
            } else {
                holds = await driver.checkPostCondition(condition)
            }
            if !holds { failed.append(condition.description) }
        }
        return report(failed.isEmpty ? nil : "Post-condition failed: \(failed.joined(separator: ", "))")
    }

    private static func perform(
        _ step: CompiledSkillStep, params: [String: String], driver: any SkillPageDriver,
        into extracted: inout [String: String]
    ) async throws {
        let value = try CompiledSkillTemplate.render(step.valueTemplate ?? "", params: params)
        switch step.action {
        case .click:
            try await driver.click(
                selector: step.primarySelector, fallbackRole: step.fallbackRole, fallbackName: step.fallbackName)
        case .fill:
            try await driver.fill(
                selector: step.primarySelector, fallbackRole: step.fallbackRole, fallbackName: step.fallbackName,
                value: value)
        case .select:
            try await driver.select(
                selector: step.primarySelector, fallbackRole: step.fallbackRole, fallbackName: step.fallbackName,
                value: value)
        case .waitForSelector:
            try await driver.waitForSelector(step.primarySelector, timeoutMs: step.timeoutMs)
        case .extractText:
            extracted[step.id] = try await driver.extractText(
                selector: step.primarySelector, fallbackRole: step.fallbackRole, fallbackName: step.fallbackName)
        case .readNetworkJSON:
            extracted[step.id] = try await driver.readNetworkJSON(urlContains: step.primarySelector)
        }
    }
}
