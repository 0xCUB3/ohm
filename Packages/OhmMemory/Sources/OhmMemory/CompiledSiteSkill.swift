import Foundation

// MARK: - Model

/// A deterministic browser action a compiled skill can replay without an LLM.
public enum CompiledSkillAction: String, Sendable, Codable, Equatable, CaseIterable {
    case click
    case fill
    case select
    case waitForSelector
    case extractText
    /// `primarySelector` holds a URL fragment; the matching response body is extracted.
    case readNetworkJSON
}

/// One replayable step. `extractText` and `readNetworkJSON` store their result under `id`.
public struct CompiledSkillStep: Sendable, Codable, Equatable {
    public var id: String
    public var action: CompiledSkillAction
    public var primarySelector: String
    public var fallbackRole: String?
    public var fallbackName: String?
    /// Value for `fill` / `select`; `{{param}}` placeholders are substituted at run time.
    public var valueTemplate: String?
    public var timeoutMs: Int

    public init(
        id: String, action: CompiledSkillAction, primarySelector: String, fallbackRole: String? = nil,
        fallbackName: String? = nil, valueTemplate: String? = nil, timeoutMs: Int = 5_000
    ) {
        self.id = id
        self.action = action
        self.primarySelector = primarySelector
        self.fallbackRole = fallbackRole
        self.fallbackName = fallbackName
        self.valueTemplate = valueTemplate
        self.timeoutMs = timeoutMs
    }
}

/// A check that must hold after the last step for the run to count as a success.
public enum SkillPostCondition: Sendable, Codable, Equatable, CustomStringConvertible {
    case urlContains(String)
    case selectorExists(String)
    case textContains(selector: String, expected: String)
    case networkStatusOK(urlContains: String)

    public var description: String {
        switch self {
        case .urlContains(let fragment): "urlContains(\"\(fragment)\")"
        case .selectorExists(let selector): "selectorExists(\"\(selector)\")"
        case .textContains(let selector, let expected): "textContains(\"\(selector)\", \"\(expected)\")"
        case .networkStatusOK(let fragment): "networkStatusOK(\"\(fragment)\")"
        }
    }
}

/// A site workflow compiled from a successful agent trace, replayable with zero LLM calls.
public struct CompiledSiteSkill: Sendable, Codable, Equatable, Identifiable {
    public var id: UUID
    public var name: String
    public var domain: String
    public var intentSignature: String
    public var version: Int
    public var healCount: Int
    public var runCount: Int
    public var steps: [CompiledSkillStep]
    public var postConditions: [SkillPostCondition]
    public var createdAt: Date
    public var updatedAt: Date

    public init(
        id: UUID = UUID(), name: String, domain: String, intentSignature: String, version: Int = 1,
        healCount: Int = 0, runCount: Int = 0, steps: [CompiledSkillStep], postConditions: [SkillPostCondition] = [],
        createdAt: Date = Date(), updatedAt: Date? = nil
    ) {
        self.id = id
        self.name = name
        self.domain = domain
        self.intentSignature = intentSignature
        self.version = version
        self.healCount = healCount
        self.runCount = runCount
        self.steps = steps
        self.postConditions = postConditions
        self.createdAt = createdAt
        self.updatedAt = updatedAt ?? createdAt
    }

    /// Every `{{param}}` name the steps reference, in first-use order.
    public var parameterNames: [String] {
        var seen: [String] = []
        for template in steps.compactMap(\.valueTemplate) {
            for name in CompiledSkillTemplate.parameterNames(in: template) where !seen.contains(name) {
                seen.append(name)
            }
        }
        return seen
    }
}

// MARK: - Templates

public enum CompiledSkillTemplateError: Error, Equatable, CustomStringConvertible {
    case missingParameter(String)

    public var description: String {
        switch self {
        case .missingParameter(let name): "missing parameter \"\(name)\""
        }
    }
}

/// `{{param}}` substitution. Single pass: substituted values are inserted literally and never re-expanded.
public enum CompiledSkillTemplate {
    public static func render(_ template: String, params: [String: String]) throws -> String {
        var output = ""
        try scan(template, literal: { output += $0 }, placeholder: { name in
            guard let value = params[name] else { throw CompiledSkillTemplateError.missingParameter(name) }
            output += value
        })
        return output
    }

    /// Rewrites `{{ name }}` as `{{name}}`.
    public static func normalize(_ template: String) -> String {
        var output = ""
        try? scan(template, literal: { output += $0 }, placeholder: { output += "{{\($0)}}" })
        return output
    }

    public static func parameterNames(in template: String) -> [String] {
        var names: [String] = []
        try? scan(template, literal: { _ in }, placeholder: { if !names.contains($0) { names.append($0) } })
        return names
    }

    static func isValidName(_ name: String) -> Bool {
        !name.isEmpty && name.unicodeScalars.allSatisfy {
            CharacterSet.alphanumerics.contains($0) || $0 == "_" || $0 == "-" || $0 == "."
        }
    }

    /// Splits `template` into literal runs and well-formed placeholders; malformed braces stay literal.
    private static func scan(
        _ template: String, literal: (String) -> Void, placeholder: (String) throws -> Void
    ) throws {
        var rest = template[...]
        while let open = rest.range(of: "{{") {
            literal(String(rest[..<open.lowerBound]))
            let afterOpen = rest[open.upperBound...]
            guard let close = afterOpen.range(of: "}}") else {
                literal(String(rest[open.lowerBound...]))
                return
            }
            let name = afterOpen[..<close.lowerBound].trimmingCharacters(in: .whitespaces)
            if isValidName(name) {
                try placeholder(name)
            } else {
                literal(String(rest[open.lowerBound..<close.upperBound]))
            }
            rest = afterOpen[close.upperBound...]
        }
        literal(String(rest))
    }
}

// MARK: - Distillation

/// One recorded step from a cold (LLM-driven) agent run.
public struct CompiledSkillTraceStep: Sendable, Codable, Equatable {
    public var action: CompiledSkillAction
    public var selector: String
    public var role: String?
    public var name: String?
    /// The literal value the agent typed or chose.
    public var value: String?
    /// When set, `value` came from this user parameter and compiles to `{{parameterName}}`.
    public var parameterName: String?
    /// Key for extracted results; becomes the compiled step's `id`.
    public var outputKey: String?
    public var timeoutMs: Int
    /// Failed attempts (retries, wrong guesses) are dropped during distillation.
    public var succeeded: Bool

    public init(
        action: CompiledSkillAction, selector: String, role: String? = nil, name: String? = nil, value: String? = nil,
        parameterName: String? = nil, outputKey: String? = nil, timeoutMs: Int = 5_000, succeeded: Bool = true
    ) {
        self.action = action
        self.selector = selector
        self.role = role
        self.name = name
        self.value = value
        self.parameterName = parameterName
        self.outputKey = outputKey
        self.timeoutMs = timeoutMs
        self.succeeded = succeeded
    }
}

public enum CompiledSkillDistiller {
    /// Compiles a successful trace into a minimal replayable skill:
    /// drops failed attempts, merges repeated waits, keeps only the last of back-to-back fills/selects on one
    /// element, drops duplicate reads between page mutations, and turns parameter values into `{{name}}`.
    public static func distill(
        name: String, domain: String, intentSignature: String, trace: [CompiledSkillTraceStep],
        postConditions: [SkillPostCondition] = [], now: Date = Date()
    ) -> CompiledSiteSkill {
        var steps: [CompiledSkillStep] = []
        // Selectors known present / reads already taken since the last mutating action.
        var waitedSinceMutation: Set<String> = []
        var readSinceMutation: Set<String> = []

        for event in trace where event.succeeded {
            let step = compile(event)
            switch step.action {
            case .waitForSelector:
                if waitedSinceMutation.contains(step.primarySelector) {
                    if let i = steps.lastIndex(where: { $0.action == .waitForSelector && $0.primarySelector == step.primarySelector }) {
                        steps[i].timeoutMs = max(steps[i].timeoutMs, step.timeoutMs)
                    }
                    continue
                }
                waitedSinceMutation.insert(step.primarySelector)
                steps.append(step)
            case .extractText, .readNetworkJSON:
                let key = "\(step.action.rawValue)|\(step.primarySelector)|\(step.id)"
                if readSinceMutation.contains(key) { continue }
                readSinceMutation.insert(key)
                steps.append(step)
            case .fill, .select:
                if let last = steps.last, last.action == step.action, last.primarySelector == step.primarySelector {
                    steps[steps.count - 1] = merged(last, with: step)
                } else {
                    steps.append(step)
                }
                waitedSinceMutation = [step.primarySelector]
                readSinceMutation.removeAll()
            case .click:
                steps.append(step)
                waitedSinceMutation.removeAll()
                readSinceMutation.removeAll()
            }
        }

        return CompiledSiteSkill(
            name: name, domain: normalizedHost(domain), intentSignature: normalizedIntent(intentSignature),
            steps: uniqueIDs(steps), postConditions: postConditions, createdAt: now)
    }

    private static func compile(_ event: CompiledSkillTraceStep) -> CompiledSkillStep {
        var template: String?
        if let parameter = event.parameterName?.trimmingCharacters(in: .whitespaces),
            CompiledSkillTemplate.isValidName(parameter)
        {
            template = "{{\(parameter)}}"
        } else if let value = event.value {
            template = CompiledSkillTemplate.normalize(value)
        }
        let isRead = event.action == .extractText || event.action == .readNetworkJSON
        return CompiledSkillStep(
            id: (isRead ? event.outputKey : nil) ?? event.action.rawValue,
            action: event.action, primarySelector: event.selector, fallbackRole: event.role,
            fallbackName: event.name, valueTemplate: (event.action == .fill || event.action == .select) ? template : nil,
            timeoutMs: event.timeoutMs)
    }

    private static func merged(_ earlier: CompiledSkillStep, with later: CompiledSkillStep) -> CompiledSkillStep {
        var step = later
        step.fallbackRole = later.fallbackRole ?? earlier.fallbackRole
        step.fallbackName = later.fallbackName ?? earlier.fallbackName
        step.timeoutMs = max(earlier.timeoutMs, later.timeoutMs)
        return step
    }

    /// Action-named ids become `click-1`, `click-2`…; output keys stay as given unless they collide.
    private static func uniqueIDs(_ steps: [CompiledSkillStep]) -> [CompiledSkillStep] {
        var counts: [String: Int] = [:]
        var used: Set<String> = []
        return steps.map { step in
            var step = step
            let isActionName = CompiledSkillAction(rawValue: step.id) != nil
            var candidate = step.id
            if isActionName || used.contains(candidate) {
                repeat {
                    counts[step.id, default: 0] += 1
                    candidate = "\(step.id)-\(counts[step.id]!)"
                } while used.contains(candidate)
            }
            used.insert(candidate)
            step.id = candidate
            return step
        }
    }
}

func normalizedHost(_ host: String) -> String {
    var host = host.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
    if let url = URL(string: host), let parsed = url.host() { host = parsed }
    if host.hasPrefix("www.") { host.removeFirst(4) }
    return host
}

func normalizedIntent(_ intent: String) -> String {
    intent.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).joined(separator: " ")
}

// MARK: - Store

/// JSON-file-backed store of compiled skills.
public actor CompiledSkillStore {
    public let fileURL: URL
    private var skills: [CompiledSiteSkill]?

    public init(fileURL: URL) {
        self.fileURL = fileURL
    }

    /// Inserts or replaces (by `id`) and persists.
    public func save(_ skill: CompiledSiteSkill) throws {
        var all = try loadAll()
        if let i = all.firstIndex(where: { $0.id == skill.id }) {
            all[i] = skill
        } else {
            all.append(skill)
        }
        try persist(all)
    }

    public func loadAll() throws -> [CompiledSiteSkill] {
        if let skills { return skills }
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            skills = []
            return []
        }
        let loaded = try JSONDecoder().decode([CompiledSiteSkill].self, from: Data(contentsOf: fileURL))
        skills = loaded
        return loaded
    }

    /// Best skill for `host` (subdomains of the skill's domain match) whose intent matches exactly,
    /// or else shares at least 60% of its words; ties go to the higher version, then the more-run skill.
    public func match(host: String, intent: String) -> CompiledSiteSkill? {
        let host = normalizedHost(host)
        let words = Set(normalizedIntent(intent).split(separator: " "))
        guard !words.isEmpty, let all = try? loadAll() else { return nil }

        let scored = all.compactMap { skill -> (CompiledSiteSkill, Double)? in
            guard host == skill.domain || host.hasSuffix("." + skill.domain) else { return nil }
            let skillWords = Set(skill.intentSignature.split(separator: " "))
            let union = words.union(skillWords).count
            let score = union == 0 ? 0 : Double(words.intersection(skillWords).count) / Double(union)
            return score >= 0.6 ? (skill, score) : nil
        }
        return scored.max { a, b in
            (a.1, a.0.version, a.0.runCount) < (b.1, b.0.version, b.0.runCount)
        }?.0
    }

    /// Counts a run for a skill whose updated copy was not saved: bumps `runCount`, and when the run
    /// healed a step, `healCount` and `version`. After `save(report.updatedSkill)`, pass `healed: false`,
    /// because the runner already bumped those.
    @discardableResult
    public func recordRunResult(id: UUID, healed: Bool, now: Date = Date()) throws -> CompiledSiteSkill? {
        var all = try loadAll()
        guard let i = all.firstIndex(where: { $0.id == id }) else { return nil }
        all[i].runCount += 1
        if healed {
            all[i].healCount += 1
            all[i].version += 1
        }
        all[i].updatedAt = now
        try persist(all)
        return all[i]
    }

    private func persist(_ all: [CompiledSiteSkill]) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try encoder.encode(all).write(to: fileURL, options: .atomic)
        skills = all
    }
}
