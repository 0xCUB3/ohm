import Foundation
import OhmCore

public struct HarnessModelCatalog: Sendable, Equatable {
    /// What Codex lists, empty until it has.
    public var codexModels: [HarnessModel]
    public var acpModelsByAgent: [String: [HarnessModel]]
    public var providerConfigs: [String: HarnessProviderConfig]

    public init(
        codexModels: [HarnessModel] = [],
        acpModelsByAgent: [String: [HarnessModel]] = [:],
        providerConfigs: [String: HarnessProviderConfig] = [:]
    ) {
        self.codexModels = codexModels
        self.acpModelsByAgent = acpModelsByAgent
        self.providerConfigs = providerConfigs
    }

    /// `"claude-sonnet-5-5"` -> `"Sonnet 5.5"`; strips date and bracket suffixes (`"-20260401"`, `"[1m]"`).
    public static func claudeDisplayName(for id: String) -> String? {
        let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let lower = trimmed.lowercased()
        if let preset = AskPack.current.models.claude.first(where: { $0.id == lower }) {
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

    /// The models `engine` offers. `listed` is its own live list, whose names win over the ones Ohm knows: an alias
    /// such as "sonnet" moves on to a new release by itself.
    public func models(
        for engine: HarnessKind,
        agentName: String? = nil,
        providerConfig: HarnessProviderConfig? = nil,
        listed: [HarnessListedModel] = []
    ) -> [HarnessModel] {
        var base: [HarnessModel]
        switch engine {
        case .claudeCode:
            base = AskPack.current.models.claude
        case .codex:
            base = codexModels.isEmpty ? AskPack.current.models.codex : codexModels
        case .acp:
            let canonical = agentName.map(HarnessProviderDescriptor.canonicalID(for:))
            if let agentName, let listed = acpModelsByAgent[agentName], !listed.isEmpty {
                base = listed
            } else if let canonical, let listed = acpModelsByAgent[canonical], !listed.isEmpty {
                base = listed
            } else if let canonical, let fallback = AskPack.current.models.acp[canonical] {
                base = fallback
            } else {
                base = []
            }
        case .foundationModels, .swiftLite:
            base = []
        }
        let names = Dictionary(listed.map { ($0.id, $0.releaseName) }, uniquingKeysWith: { first, _ in first })
        base = base.map { model in
            guard let name = names[model.id] else { return model }
            return HarnessModel(
                id: model.id, name: name, efforts: model.efforts, defaultEffort: model.defaultEffort,
                supportsFast: model.supportsFast, isDefault: model.isDefault)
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
        let known = AskPack.current.models
        let codex = codexModels.isEmpty ? known.codex : codexModels
        let allKnown = known.claude + codex + known.acp.values.flatMap { $0 }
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
