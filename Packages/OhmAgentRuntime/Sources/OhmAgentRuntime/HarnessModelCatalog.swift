import Foundation
import OhmCore

public struct HarnessModel: Sendable, Hashable, Identifiable, Codable {
    public let id: String
    public let name: String
    public let efforts: [HarnessReasoningEffort]
    public let defaultEffort: HarnessReasoningEffort
    public let supportsFast: Bool
    public let fastTierID: String?
    public let isDefault: Bool

    public init(
        id: String,
        name: String,
        efforts: [HarnessReasoningEffort],
        defaultEffort: HarnessReasoningEffort,
        supportsFast: Bool = false,
        fastTierID: String? = nil,
        isDefault: Bool = false
    ) {
        self.id = id
        self.name = name
        self.efforts = efforts
        self.defaultEffort = defaultEffort
        self.supportsFast = supportsFast
        self.fastTierID = fastTierID ?? (supportsFast ? "priority" : nil)
        self.isDefault = isDefault
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        efforts = try c.decode([HarnessReasoningEffort].self, forKey: .efforts)
        defaultEffort = try c.decode(HarnessReasoningEffort.self, forKey: .defaultEffort)
        supportsFast = try c.decodeIfPresent(Bool.self, forKey: .supportsFast) ?? false
        fastTierID = try c.decodeIfPresent(String.self, forKey: .fastTierID) ?? (supportsFast ? "priority" : nil)
        isDefault = try c.decodeIfPresent(Bool.self, forKey: .isDefault) ?? false
    }
}

public struct HarnessModelCatalog: Sendable, Equatable {
    public var codexModels: [HarnessModel]
    public var acpModelsByAgent: [String: [HarnessModel]]
    public var claudeResolvedNames: [String: String]
    public var providerConfigs: [String: HarnessProviderConfig]

    public init(
        codexModels: [HarnessModel] = HarnessModelCatalog.defaultCodexModels,
        acpModelsByAgent: [String: [HarnessModel]] = [:],
        claudeResolvedNames: [String: String] = [:],
        providerConfigs: [String: HarnessProviderConfig] = [:]
    ) {
        self.codexModels = codexModels
        self.acpModelsByAgent = acpModelsByAgent
        self.claudeResolvedNames = claudeResolvedNames
        self.providerConfigs = providerConfigs
    }

    public static let claudeModels: [HarnessModel] = [
        HarnessModel(
            id: "fable",
            name: "Fable 5.2",
            efforts: [.off, .low, .medium, .high, .xhigh, .max],
            defaultEffort: .high,
            supportsFast: true,
            isDefault: false
        ),
        HarnessModel(
            id: "sonnet",
            name: "Sonnet 5.5",
            efforts: [.off, .low, .medium, .high, .xhigh, .max],
            defaultEffort: .high,
            supportsFast: false,
            isDefault: true
        ),
        HarnessModel(
            id: "opus",
            name: "Opus 5.5",
            efforts: [.off, .low, .medium, .high, .xhigh, .max],
            defaultEffort: .medium,
            supportsFast: true,
            isDefault: false
        ),
        HarnessModel(
            id: "haiku",
            name: "Haiku 5.5",
            efforts: [.off, .low, .medium, .high, .xhigh, .max],
            defaultEffort: .medium,
            supportsFast: false,
            isDefault: false
        ),
    ]

    /// Fallback Codex inventory before `model/list` returns or when Codex hasn't been probed yet.
    public static let defaultCodexModels: [HarnessModel] = [
        HarnessModel(
            id: "gpt-6.2-sol",
            name: "GPT-6.2 Sol",
            efforts: [.off, .low, .medium, .high, .xhigh, .max],
            defaultEffort: .low,
            supportsFast: true,
            isDefault: true
        ),
        HarnessModel(
            id: "gpt-6.2-astra",
            name: "GPT-6.2 Astra",
            efforts: [.off, .low, .medium, .high, .xhigh, .max],
            defaultEffort: .low,
            supportsFast: true,
            isDefault: false
        ),
        HarnessModel(
            id: "gpt-6.1-terra",
            name: "GPT-6.1 Terra",
            efforts: [.off, .low, .medium, .high, .xhigh, .max],
            defaultEffort: .low,
            supportsFast: true,
            isDefault: false
        ),
        HarnessModel(
            id: "gpt-6.1-sol",
            name: "GPT-6.1 Sol",
            efforts: [.off, .low, .medium, .high, .xhigh, .max],
            defaultEffort: .low,
            supportsFast: true,
            isDefault: false
        ),
        HarnessModel(
            id: "gpt-6-astra",
            name: "GPT-6 Astra",
            efforts: [.off, .low, .medium, .high, .xhigh, .max],
            defaultEffort: .medium,
            supportsFast: true,
            isDefault: false
        ),
        HarnessModel(
            id: "gpt-6-luna",
            name: "GPT-6 Luna",
            efforts: [.off, .low, .medium, .high, .xhigh, .max],
            defaultEffort: .medium,
            supportsFast: true,
            isDefault: false
        ),
        HarnessModel(
            id: "gpt-5.4",
            name: "GPT-5.4",
            efforts: [.off, .low, .medium, .high, .xhigh],
            defaultEffort: .medium,
            supportsFast: true,
            isDefault: false
        ),
    ]

    /// Fallback ACP provider catalogs used before live ACP discovery responds.
    public static let defaultACPModelsByProvider: [String: [HarnessModel]] = [
        "antigravity": [
            HarnessModel(
                id: "gemini-4-neon", name: "Gemini 4 Neon", efforts: [.off, .low, .medium, .high, .xhigh],
                defaultEffort: .high, isDefault: true),
            HarnessModel(
                id: "gemini-4-carbon", name: "Gemini 4 Carbon", efforts: [.off, .low, .medium, .high],
                defaultEffort: .high),
            HarnessModel(
                id: "gemini-4-argon", name: "Gemini 4 Argon", efforts: [.off, .low, .medium, .high],
                defaultEffort: .high),
            HarnessModel(
                id: "gemini-4-hydrogen", name: "Gemini 4 Hydrogen", efforts: [.off, .low, .medium, .high, .xhigh],
                defaultEffort: .high),
            HarnessModel(
                id: "gemini-3.8-flash", name: "Gemini 3.8 Flash", efforts: [.off, .low, .medium, .high],
                defaultEffort: .medium),
        ],
        "grok": [
            HarnessModel(id: "grok-build", name: "Grok Build", efforts: [], defaultEffort: .low, isDefault: true)
        ],
        "fx": [
            HarnessModel(
                id: "default", name: "fx Default", efforts: [.off, .low, .medium, .high, .xhigh, .max],
                defaultEffort: .medium, isDefault: true)
        ],
        "kiro": [
            HarnessModel(
                id: "default", name: "Kiro Default", efforts: [.off, .low, .medium, .high], defaultEffort: .medium,
                isDefault: true)
        ],
        "pi": [
            HarnessModel(
                id: "default", name: "Pi Default", efforts: [.off, .low, .medium, .high], defaultEffort: .medium,
                isDefault: true)
        ],
    ]

    /// `"claude-sonnet-5-5"` -> `"Sonnet 5.5"`; strips date and bracket suffixes (`"-20260401"`, `"[1m]"`).
    public static func claudeDisplayName(for id: String) -> String? {
        let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let lower = trimmed.lowercased()
        if let preset = claudeModels.first(where: { $0.id == lower }) {
            return preset.name
        }
        let bare =
            lower
            .replacingOccurrences(of: #"\[.*\]$"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"-\d{8}$"#, with: "", options: .regularExpression)
        let parts = bare.split(separator: "-")
        guard parts.count >= 3, parts[0] == "claude" else { return nil }
        let family = parts[1].capitalized
        let versionParts = parts.dropFirst(2)
        if versionParts.allSatisfy({ $0.allSatisfy(\.isNumber) }) {
            return "\(family) \(versionParts.joined(separator: "."))"
        }
        return "\(family) \(versionParts.map { $0.capitalized }.joined(separator: " "))"
    }

    public func models(
        for engine: HarnessKind,
        agentName: String? = nil,
        providerConfig: HarnessProviderConfig? = nil
    ) -> [HarnessModel] {
        let base: [HarnessModel]
        switch engine {
        case .claudeCode:
            base = Self.claudeModels.map { model in
                guard let resolved = claudeResolvedNames[model.id] else { return model }
                return HarnessModel(
                    id: model.id,
                    name: resolved,
                    efforts: model.efforts,
                    defaultEffort: model.defaultEffort,
                    supportsFast: model.supportsFast,
                    isDefault: model.isDefault
                )
            }
        case .codex:
            base = codexModels.isEmpty ? Self.defaultCodexModels : codexModels
        case .acp:
            let canonical = agentName.map(HarnessProviderDescriptor.canonicalID(for:))
            if let agentName, let listed = acpModelsByAgent[agentName], !listed.isEmpty {
                base = listed
            } else if let canonical, let listed = acpModelsByAgent[canonical], !listed.isEmpty {
                base = listed
            } else if let canonical, let fallback = Self.defaultACPModelsByProvider[canonical] {
                base = fallback
            } else {
                base = []
            }
        case .foundationModels, .swiftLite:
            base = []
        }
        let resolvedConfig: HarnessProviderConfig? = {
            if let providerConfig { return providerConfig }
            switch engine {
            case .claudeCode: return providerConfigs["claude"]
            case .codex: return providerConfigs["codex"]
            case .acp:
                guard let agentName else { return nil }
                return providerConfigs[agentName]
                    ?? providerConfigs[HarnessProviderDescriptor.canonicalID(for: agentName)]
            case .foundationModels, .swiftLite: return nil
            }
        }()
        return Self.applyProviderPreferences(base, config: resolvedConfig, engine: engine)
    }

    private static func applyProviderPreferences(
        _ base: [HarnessModel],
        config: HarnessProviderConfig?,
        engine: HarnessKind
    ) -> [HarnessModel] {
        guard let config else { return base }
        var combined = base
        let existingIDs = Set(combined.map(\.id))
        for raw in config.customModels {
            let id = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !id.isEmpty, !existingIDs.contains(id) else { continue }
            combined.append(
                HarnessModel(
                    id: id,
                    name: id,
                    efforts: engine == .acp ? [.off, .low, .medium, .high] : HarnessReasoningEffort.standardScale,
                    defaultEffort: .medium
                ))
        }
        let hidden = Set(config.hiddenModels)
        if !hidden.isEmpty {
            combined.removeAll { hidden.contains($0.id) }
        }
        let favorites = Set(config.favoriteModels)
        if !favorites.isEmpty {
            let starred = combined.filter { favorites.contains($0.id) }
            let rest = combined.filter { !favorites.contains($0.id) }
            combined = starred + rest
        }
        return combined
    }

    /// The models of `provider` that can name a chat, the best first: only a signed-in agent that runs with its tools
    /// off has any. `listed` is its own live catalog; without one its models can be chosen but none is known small.
    func titleModels(of provider: RemoteProviderStatus, listed: [HarnessListedModel])
        -> [(model: ChatTitleModel, cost: Double)]
    {
        guard provider.isReadyToRun, provider.authStatus == HarnessAuthStatus.authenticated.rawValue,
            let kind = HarnessProviderDescriptor.builtIn.first(where: { $0.id == provider.baseKindID })?.harnessKind,
            let tier = Self.smallTier(of: kind)
        else { return [] }
        let known =
            listed.isEmpty
            ? models(for: kind).map { HarnessListedModel(id: $0.id, name: $0.name, summary: "") } : listed
        return tier.ranked(known).map { model, isSmall in
            let choice = ChatTitleModel(
                providerID: provider.id, modelID: model.id, title: model.name, providerTitle: provider.title,
                isSmall: isSmall)
            return (choice, model.titleCost ?? .infinity)
        }
    }

    /// Only the agents Ohm can run without tools say how their catalogs mark a small model.
    private static func smallTier(of kind: HarnessKind) -> HarnessSmallTier? {
        switch kind {
        case .claudeCode: ClaudeCodeHarness.smallTier
        case .codex: CodexHarness.smallTier
        case .acp, .foundationModels, .swiftLite: nil
        }
    }

    public func defaultModel(for engine: HarnessKind, agentName: String? = nil) -> HarnessModel? {
        let list = models(for: engine, agentName: agentName)
        return list.first(where: \.isDefault) ?? list.first
    }

    public func model(id: String?, engine: HarnessKind, agentName: String? = nil) -> HarnessModel? {
        let list = models(for: engine, agentName: agentName)
        if let id, !id.isEmpty {
            return list.first(where: { $0.id == id })
        }
        return list.first(where: \.isDefault) ?? list.first
    }

    public func displayName(for modelID: String, engine: HarnessKind? = nil) -> String {
        if engine == .claudeCode || modelID.lowercased().hasPrefix("claude-") {
            if let name = Self.claudeDisplayName(for: modelID) { return name }
        }
        let allKnown = Self.claudeModels + codexModels + Self.defaultACPModelsByProvider.values.flatMap { $0 }
        if let hit = allKnown.first(where: { $0.id == modelID }) {
            return hit.name
        }
        if modelID == "apple-intelligence" {
            return "Apple Intelligence"
        }
        return
            modelID
            .replacingOccurrences(of: #"-\d{8}$"#, with: "", options: .regularExpression)
    }
}
